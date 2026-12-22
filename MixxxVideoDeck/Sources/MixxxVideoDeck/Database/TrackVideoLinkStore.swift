import Foundation
import os

/// Persistent mapping from a Mixxx audio track's SysEx `TrackFingerprint`
/// to a user-chosen companion video file or ambient loop clip.
/// Lets DJs play any audio-only MP3/WAV and have their preferred video auto-load every future time.
public final class TrackVideoLinkStore: @unchecked Sendable {
    public struct LinkEntry: Codable, Equatable, Sendable {
        public let fingerprintKey: String
        public let durationMs: Int
        public let videoPath: String
        public let displayTitle: String
    }

    private static let defaultsKey = "MixxxVision.TrackVideoLinks.v1"
    private let lock = OSAllocatedUnfairLock(initialState: [String: LinkEntry]())

    public init() {
        load()
    }

    public static func key(for fingerprint: TrackFingerprint) -> String {
        "\(fingerprint.durationMs)|\(fingerprint.sampleRate)|\(fingerprint.trackSamples)"
    }

    public func link(fingerprint: TrackFingerprint, videoURL: URL, displayTitle: String) {
        let resolved = ProResTranscoder.resolveFileURL(videoURL)
        let k = Self.key(for: fingerprint)
        let entry = LinkEntry(
            fingerprintKey: k,
            durationMs: Int(fingerprint.durationMs),
            videoPath: resolved.path,
            displayTitle: displayTitle
        )
        lock.withLock { $0[k] = entry }
        save()
    }

    public func unlink(fingerprint: TrackFingerprint) {
        let k = Self.key(for: fingerprint)
        lock.withLock { _ = $0.removeValue(forKey: k) }
        save()
    }

    public func isLinked(fingerprint: TrackFingerprint?) -> Bool {
        guard let fingerprint else { return false }
        let k = Self.key(for: fingerprint)
        return lock.withLock { $0[k] != nil }
    }

    public func match(fingerprint: TrackFingerprint) -> MatchedVideoTrack? {
        let exactKey = Self.key(for: fingerprint)
        let entry: LinkEntry? = lock.withLock { map in
            if let exact = map[exactKey] {
                return exact
            }
            // Secondary fuzzy match on duration (±40ms) if Mixxx reports slightly different sample count
            return map.values.first(where: { abs($0.durationMs - Int(fingerprint.durationMs)) <= 40 })
        }
        guard let entry, FileManager.default.fileExists(atPath: entry.videoPath) else {
            return nil
        }
        return MatchedVideoTrack(
            videoURL: URL(fileURLWithPath: entry.videoPath),
            displayTitle: entry.displayTitle,
            durationSeconds: Double(entry.durationMs) / 1000.0
        )
    }

    public func allEntries() -> [LinkEntry] {
        lock.withLock { Array($0.values) }
    }

    public func replaceAll(with entries: [LinkEntry]) {
        lock.withLock { map in
            map.removeAll()
            for e in entries {
                map[e.fingerprintKey] = e
            }
        }
        save()
    }

    public var count: Int {
        lock.withLock { $0.count }
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
              let decoded = try? JSONDecoder().decode([LinkEntry].self, from: data) else {
            return
        }
        lock.withLock { map in
            for e in decoded {
                map[e.fingerprintKey] = e
            }
        }
    }

    private func save() {
        let list = allEntries()
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }
}
