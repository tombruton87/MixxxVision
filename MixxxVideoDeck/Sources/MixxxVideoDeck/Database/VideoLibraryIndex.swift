import AppKit
@preconcurrency import AVFoundation
import Foundation
import os

/// Fast in-memory duration fingerprint index of local video folders.
/// Allows instant (<0.1ms) automatic track loading from Mixxx's SysEx TrackFingerprint
/// even for newly downloaded videos or when Mixxx's sandbox container isn't granted TCC access.
public final class VideoLibraryIndex: @unchecked Sendable {
    private static let bookmarksKey = "MixxxVideoDeck.VideoFolderBookmarks"
    private static let videoExtensions: Set<String> = ["mp4", "mov", "m4v"]

    private struct IndexedVideo {
        let url: URL
        let durationSeconds: Double
        let title: String
    }

    private struct State {
        var folderURLs: [URL] = []
        var videos: [IndexedVideo] = []
        var isScanning: Bool = false
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())
    public var onIndexUpdated: ((_ folderCount: Int, _ videoCount: Int, _ isScanning: Bool) -> Void)?

    public init() {}

    public func loadSavedFoldersAndScan() {
        var restored: [URL] = []
        if let saved = UserDefaults.standard.array(forKey: Self.bookmarksKey) as? [Data] {
            for data in saved {
                var stale = false
                if let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) {
                    _ = url.startAccessingSecurityScopedResource()
                    restored.append(url.standardizedFileURL)
                }
            }
        }
        lock.withLockUnchecked { $0.folderURLs = restored }
        if !restored.isEmpty {
            rescanAll()
        }
    }

    @MainActor
    public func promptAndAddFolder() {
        let panel = NSOpenPanel()
        panel.title = "Select Your Music Videos Folder"
        panel.message = "MixxxVision will index video durations so tracks loaded in Mixxx auto-load instantly."
        panel.prompt = "Add Video Folder"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true

        if panel.runModal() == .OK {
            addFolders(panel.urls)
        }
    }

    public func addFolders(_ urls: [URL]) {
        let normalized = urls.map { $0.standardizedFileURL }
        let updated: [URL] = lock.withLockUnchecked { state in
            for u in normalized where !state.folderURLs.contains(u) {
                state.folderURLs.append(u)
            }
            return state.folderURLs
        }
        saveBookmarks(for: updated)
        rescanAll()
    }

    public func rescanAll() {
        let folders = lock.withLockUnchecked { state -> [URL] in
            state.isScanning = true
            return state.folderURLs
        }
        notifyStatus()

        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            var found: [IndexedVideo] = []
            let fm = FileManager.default

            for folder in folders {
                guard let enumerator = fm.enumerator(
                    at: folder,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]
                ) else { continue }

                var candidateURLs: [URL] = []
                while let next = enumerator.nextObject() as? URL {
                    let ext = next.pathExtension.lowercased()
                    if Self.videoExtensions.contains(ext) {
                        candidateURLs.append(next)
                    }
                }

                for videoURL in candidateURLs {
                    let asset = AVURLAsset(url: videoURL)
                    if let dur = try? await asset.load(.duration) {
                        let sec = CMTimeGetSeconds(dur)
                        if sec.isFinite && sec > 0.5 {
                            found.append(IndexedVideo(
                                url: videoURL,
                                durationSeconds: sec,
                                title: videoURL.deletingPathExtension().lastPathComponent
                            ))
                        }
                    }
                }
            }

            self.lock.withLockUnchecked { state in
                state.videos = found
                state.isScanning = false
            }
            DiagLog.log("VideoLibraryIndex: indexed \(found.count) videos across \(folders.count) folders")
            self.notifyStatus()
        }
    }

    /// Instant in-memory match by TrackFingerprint duration (+/- 1.5s, closest wins).
    public func match(fingerprint: TrackFingerprint) -> MatchedVideoTrack? {
        guard fingerprint.durationMs > 0 else { return nil }
        let target = fingerprint.durationSeconds

        let best: IndexedVideo? = lock.withLockUnchecked { state in
            var closest: (delta: Double, video: IndexedVideo)?
            for v in state.videos {
                let d = abs(v.durationSeconds - target)
                if d <= 1.5 {
                    if closest == nil || d < closest!.delta {
                        closest = (d, v)
                    }
                }
            }
            return closest?.video
        }

        guard let best else { return nil }
        DiagLog.log("VideoLibraryIndex MATCH: \(best.url.path) (delta=\(String(format: "%.3f", abs(best.durationSeconds - target)))s)")
        return MatchedVideoTrack(
            videoURL: best.url,
            displayTitle: best.title,
            durationSeconds: best.durationSeconds
        )
    }

    private func saveBookmarks(for urls: [URL]) {
        let dataList = urls.compactMap { try? $0.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) }
        UserDefaults.standard.set(dataList, forKey: Self.bookmarksKey)
    }

    private func notifyStatus() {
        let (fc, vc, scanning) = lock.withLockUnchecked { ($0.folderURLs.count, $0.videos.count, $0.isScanning) }
        DispatchQueue.main.async { [weak self] in
            self?.onIndexUpdated?(fc, vc, scanning)
        }
    }
}
