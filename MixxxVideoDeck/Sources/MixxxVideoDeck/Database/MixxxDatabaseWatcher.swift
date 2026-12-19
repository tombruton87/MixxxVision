import AppKit
import Foundation
import SQLite3

public struct MatchedVideoTrack: Equatable, Sendable {
    public let videoURL: URL
    public let displayTitle: String
    public let durationSeconds: Double
}

public protocol MixxxDatabaseWatcherDelegate: AnyObject {
    func databaseWatcher(_ watcher: MixxxDatabaseWatcher, didChangeStatus status: String, dbPath: String?, needsAuthorization: Bool)
    func databaseWatcher(_ watcher: MixxxDatabaseWatcher, didDetectLatestHistoryTrack track: MatchedVideoTrack)
}

/// Watches Mixxx's SQLite database (`mixxxdb.sqlite` + `-wal`) via `DispatchSource`
/// and resolves loaded tracks to local `.mp4` / `.mov` / `.m4v` files (including
/// sibling video files next to audio tracks like `Song.mp3` -> `Song.mp4`).
public final class MixxxDatabaseWatcher: @unchecked Sendable {
    public weak var delegate: MixxxDatabaseWatcherDelegate?

    private static let videoExtensions: Set<String> = ["mp4", "mov", "m4v"]
    private static let dbFolderBookmarkKey = "MixxxVideoDeck.MixxxDBFolderBookmark"

    private let ioQueue = DispatchQueue(label: "com.mixxxvideodeck.dbwatcher", qos: .userInitiated)
    private var directorySource: DispatchSourceFileSystemObject?
    private var walSource: DispatchSourceFileSystemObject?
    private var directoryFD: Int32 = -1
    private var walFD: Int32 = -1
    private var authorizedFolderURL: URL?

    public private(set) var activeDBPath: String?
    public private(set) var needsAuthorization: Bool = false
    private var lastSeenHistoryEntryKey: String?

    public init() {}

    deinit {
        stop()
    }

    public func start() {
        ioQueue.async { [weak self] in
            self?.restoreAuthorizedFolderBookmark()
            self?.discoverAndWatch()
        }
    }

    /// Prompts the user once via standard macOS `NSOpenPanel` pre-navigated to Mixxx's data directory
    /// so macOS grants persistent read access to `mixxxdb.sqlite` inside Mixxx's container.
    @MainActor
    public func requestDatabaseFolderAccess() {
        let panel = NSOpenPanel()
        panel.title = "Grant Read Access to Mixxx Database Folder"
        panel.message = "Click 'Grant Access' so MixxxVision can auto-load videos when you drop tracks onto Mixxx decks."
        panel.prompt = "Grant Access"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true

        if let existingDB = activeDBPath {
            panel.directoryURL = URL(fileURLWithPath: existingDB).deletingLastPathComponent()
        } else {
            let home = FileManager.default.homeDirectoryForCurrentUser
            let containerMixxx = home.appendingPathComponent("Library/Containers/org.mixxx.mixxx/Data/Library/Application Support/Mixxx")
            if FileManager.default.fileExists(atPath: containerMixxx.path) {
                panel.directoryURL = containerMixxx
            }
        }

        if panel.runModal() == .OK, let folderURL = panel.url {
            if let bookmark = try? folderURL.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
                UserDefaults.standard.set(bookmark, forKey: Self.dbFolderBookmarkKey)
            }
            ioQueue.async { [weak self] in
                guard let self else { return }
                self.authorizedFolderURL = folderURL.standardizedFileURL
                self.discoverAndWatch()
            }
        }
    }

    private func restoreAuthorizedFolderBookmark() {
        guard let data = UserDefaults.standard.data(forKey: Self.dbFolderBookmarkKey) else { return }
        var stale = false
        if let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) {
            _ = url.startAccessingSecurityScopedResource()
            authorizedFolderURL = url.standardizedFileURL
            DiagLog.log("DB watcher: restored bookmark for \(url.path)")
        }
    }

    public func stop() {
        ioQueue.sync {
            tearDownWatchers()
        }
    }

    /// Resolves a TrackFingerprint sent over SysEx from MixxxVideoBridge.js into a local video URL.
    public func resolveTrack(for fingerprint: TrackFingerprint, completion: @escaping @Sendable (MatchedVideoTrack?) -> Void) {
        ioQueue.async { [weak self] in
            guard let self else {
                completion(nil)
                return
            }
            if self.activeDBPath == nil {
                self.discoverAndWatch()
            }
            guard let dbPath = self.activeDBPath else {
                completion(nil)
                return
            }

            let match = self.queryTrackByFingerprint(dbPath: dbPath, fingerprint: fingerprint)
            completion(match)
        }
    }

    /// Standard Mixxx SQLite database locations on macOS.
    public static func candidateDatabasePaths() -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            "\(home)/Library/Containers/org.mixxx.mixxx/Data/Library/Application Support/Mixxx/mixxxdb.sqlite",
            "\(home)/Library/Application Support/Mixxx/mixxxdb.sqlite"
        ]
    }

    private func discoverAndWatch() {
        tearDownWatchers()

        let fm = FileManager.default
        var candidates = Self.candidateDatabasePaths()
        if let authFolder = authorizedFolderURL {
            let authDB = authFolder.appendingPathComponent("mixxxdb.sqlite").path
            if !candidates.contains(authDB) {
                candidates.insert(authDB, at: 0)
            }
        }
        for path in candidates {
            DiagLog.log("DB candidate check: \(path) exists=\(fm.fileExists(atPath: path)) readable=\(fm.isReadableFile(atPath: path))")
        }
        let existing = candidates
            .filter { fm.fileExists(atPath: $0) }
            .sorted { a, b in
                let dateA = (try? fm.attributesOfItem(atPath: a)[.modificationDate] as? Date) ?? .distantPast
                let dateB = (try? fm.attributesOfItem(atPath: b)[.modificationDate] as? Date) ?? .distantPast
                return dateA > dateB
            }

        guard let chosenPath = existing.first else {
            activeDBPath = nil
            needsAuthorization = false
            DiagLog.log("DB watcher: no mixxxdb.sqlite found")
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.delegate?.databaseWatcher(self, didChangeStatus: "Mixxx DB not found", dbPath: nil, needsAuthorization: false)
            }
            return
        }

        activeDBPath = chosenPath
        DiagLog.log("DB watcher: using \(chosenPath)")

        // Test whether macOS TCC permits reading mixxxdb.sqlite right now
        if let testDB = openReadOnly(dbPath: chosenPath) {
            sqlite3_close(testDB)
            needsAuthorization = false
        } else {
            needsAuthorization = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.delegate?.databaseWatcher(self, didChangeStatus: "Grant Mixxx DB Access", dbPath: chosenPath, needsAuthorization: true)
            }
            return
        }

        let dirPath = (chosenPath as NSString).deletingLastPathComponent
        watchDirectory(atPath: dirPath, dbPath: chosenPath)
        watchWALIfPresent(dbPath: chosenPath)

        // Seed baseline history key so we don't fire stale history from a prior session on startup
        lastSeenHistoryEntryKey = queryLatestHistoryKey(dbPath: chosenPath)

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.delegate?.databaseWatcher(self, didChangeStatus: "Mixxx DB Connected", dbPath: chosenPath, needsAuthorization: false)
        }
    }

    private func watchDirectory(atPath dirPath: String, dbPath: String) {
        let fd = open(dirPath, O_EVTONLY)
        guard fd >= 0 else { return }
        directoryFD = fd

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .rename, .attrib],
            queue: ioQueue
        )

        source.setEventHandler { [weak self] in
            guard let self else { return }
            self.watchWALIfPresent(dbPath: dbPath)
            self.checkHistoryUpdate(dbPath: dbPath)
        }

        source.setCancelHandler { [weak self] in
            if let fd = self?.directoryFD, fd >= 0 {
                close(fd)
                self?.directoryFD = -1
            }
        }

        directorySource = source
        source.resume()
    }

    private func watchWALIfPresent(dbPath: String) {
        let walPath = dbPath + "-wal"
        let targetPath = FileManager.default.fileExists(atPath: walPath) ? walPath : dbPath

        if walSource != nil { return }

        let fd = open(targetPath, O_EVTONLY)
        guard fd >= 0 else { return }
        walFD = fd

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .delete, .rename],
            queue: ioQueue
        )

        source.setEventHandler { [weak self] in
            guard let self else { return }
            let flags = source.data
            if flags.contains(.delete) || flags.contains(.rename) {
                self.walSource?.cancel()
                self.walSource = nil
            }
            self.checkHistoryUpdate(dbPath: dbPath)
        }

        source.setCancelHandler { [weak self] in
            if let fd = self?.walFD, fd >= 0 {
                close(fd)
                self?.walFD = -1
            }
        }

        walSource = source
        source.resume()
    }

    private func tearDownWatchers() {
        directorySource?.cancel()
        directorySource = nil
        walSource?.cancel()
        walSource = nil
    }

    // MARK: - SQLite Read-Only Queries

    private func openReadOnly(dbPath: String) -> OpaquePointer? {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        let rc = sqlite3_open_v2(dbPath, &db, flags, nil)
        guard rc == SQLITE_OK, let handle = db else {
            let err = db.flatMap { sqlite3_errmsg($0) }.map { String(cString: $0) } ?? "rc=\(rc)"
            DiagLog.log("DB openReadOnly FAILED (\(dbPath)): \(err)")
            if let db { sqlite3_close(db) }
            return nil
        }
        sqlite3_busy_timeout(handle, 150)
        return handle
    }

    private func queryTrackByFingerprint(dbPath: String, fingerprint: TrackFingerprint) -> MatchedVideoTrack? {
        guard fingerprint.durationMs > 0, let db = openReadOnly(dbPath: dbPath) else {
            DiagLog.log("DB query skipped: durMs=\(fingerprint.durationMs)")
            return nil
        }
        defer { sqlite3_close(db) }

        // Mixxx stores `library.duration` in seconds (FLOAT) and `library.samplerate` in Hz.
        // Widen search to +/- 1.5s and rank closest duration + exact samplerate + video file highest.
        let sql = """
            SELECT tl.location, COALESCE(l.artist, ''), COALESCE(l.title, ''), l.duration, l.samplerate
            FROM library l
            JOIN track_locations tl ON l.location = tl.id
            WHERE l.duration BETWEEN ? AND ?
            ORDER BY ABS(l.duration - ?) ASC
            LIMIT 30;
            """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let err = String(cString: sqlite3_errmsg(db))
            DiagLog.log("DB query prepare FAILED: \(err)")
            return nil
        }
        defer { sqlite3_finalize(stmt) }

        let targetDur = fingerprint.durationSeconds
        sqlite3_bind_double(stmt, 1, targetDur - 1.5)
        sqlite3_bind_double(stmt, 2, targetDur + 1.5)
        sqlite3_bind_double(stmt, 3, targetDur)

        var bestMatch: (score: Double, track: MatchedVideoTrack)?
        var rowCount = 0

        while sqlite3_step(stmt) == SQLITE_ROW {
            rowCount += 1
            guard let locCStr = sqlite3_column_text(stmt, 0) else { continue }
            let rawPath = String(cString: locCStr)
            let artist = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
            let title = sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? ""
            let duration = sqlite3_column_double(stmt, 3)
            let sampleRate = UInt32(max(0, sqlite3_column_int(stmt, 4)))

            guard let videoURL = Self.resolvePlayableVideoURL(fromMixxxPath: rawPath) else {
                if rowCount <= 5 {
                    DiagLog.log("DB candidate had no video file: \(rawPath) (dur=\(duration))")
                }
                continue
            }

            let durDelta = abs(duration - targetDur)
            var score = 100.0 - (durDelta * 500.0)
            if fingerprint.sampleRate > 0 && sampleRate == fingerprint.sampleRate {
                score += 25.0
            }
            let ext = URL(fileURLWithPath: rawPath).pathExtension.lowercased()
            if Self.videoExtensions.contains(ext) {
                score += 15.0
            }

            let displayTitle = Self.formatTitle(artist: artist, title: title, fallbackURL: videoURL)
            let candidate = MatchedVideoTrack(videoURL: videoURL, displayTitle: displayTitle, durationSeconds: duration)

            if bestMatch == nil || score > bestMatch!.score {
                bestMatch = (score, candidate)
            }
        }

        DiagLog.log("DB query for dur=\(String(format: "%.3f", targetDur))s sr=\(fingerprint.sampleRate): rows=\(rowCount) matched=\(bestMatch?.track.videoURL.path ?? "NONE")")
        return bestMatch?.track
    }

    private func queryLatestHistoryKey(dbPath: String) -> String? {
        guard let db = openReadOnly(dbPath: dbPath) else { return nil }
        defer { sqlite3_close(db) }

        let sql = """
            SELECT pt.id, tl.location
            FROM PlaylistTracks pt
            JOIN Playlists p ON pt.playlist_id = p.id
            JOIN library l ON pt.track_id = l.id
            JOIN track_locations tl ON l.location = tl.id
            WHERE p.hidden = 2
            ORDER BY pt.pl_datetime_added DESC, pt.id DESC
            LIMIT 1;
            """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }

        if sqlite3_step(stmt) == SQLITE_ROW {
            let rowID = sqlite3_column_int64(stmt, 0)
            let loc = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
            return "\(rowID):\(loc)"
        }
        return nil
    }

    private func checkHistoryUpdate(dbPath: String) {
        guard let db = openReadOnly(dbPath: dbPath) else { return }
        defer { sqlite3_close(db) }

        let sql = """
            SELECT pt.id, tl.location, COALESCE(l.artist, ''), COALESCE(l.title, ''), l.duration
            FROM PlaylistTracks pt
            JOIN Playlists p ON pt.playlist_id = p.id
            JOIN library l ON pt.track_id = l.id
            JOIN track_locations tl ON l.location = tl.id
            WHERE p.hidden = 2
            ORDER BY pt.pl_datetime_added DESC, pt.id DESC
            LIMIT 1;
            """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }

        guard sqlite3_step(stmt) == SQLITE_ROW else { return }
        let rowID = sqlite3_column_int64(stmt, 0)
        guard let locCStr = sqlite3_column_text(stmt, 1) else { return }
        let rawPath = String(cString: locCStr)
        let key = "\(rowID):\(rawPath)"

        guard key != lastSeenHistoryEntryKey else { return }
        lastSeenHistoryEntryKey = key

        let artist = sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? ""
        let title = sqlite3_column_text(stmt, 3).map { String(cString: $0) } ?? ""
        let duration = sqlite3_column_double(stmt, 4)

        guard let videoURL = Self.resolvePlayableVideoURL(fromMixxxPath: rawPath) else { return }
        let displayTitle = Self.formatTitle(artist: artist, title: title, fallbackURL: videoURL)
        let track = MatchedVideoTrack(videoURL: videoURL, displayTitle: displayTitle, durationSeconds: duration)

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.delegate?.databaseWatcher(self, didDetectLatestHistoryTrack: track)
        }
    }

    /// Accepts `.mp4` / `.mov` / `.m4v` directly, or looks for a sibling video file next to an audio file.
    public static func resolvePlayableVideoURL(fromMixxxPath rawPath: String) -> URL? {
        let fm = FileManager.default
        let url = URL(fileURLWithPath: rawPath)
        let ext = url.pathExtension.lowercased()

        if videoExtensions.contains(ext), fm.fileExists(atPath: url.path) {
            return url
        }

        // Companion video check: e.g. `/Music/Song.mp3` -> `/Music/Song.mp4` or `.mov`
        let baseURL = url.deletingPathExtension()
        for candidateExt in ["mp4", "mov", "m4v"] {
            let candidate = baseURL.appendingPathExtension(candidateExt)
            if fm.fileExists(atPath: candidate.path) {
                return candidate
            }
        }

        return nil
    }

    private static func formatTitle(artist: String, title: String, fallbackURL: URL) -> String {
        let cleanArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanArtist.isEmpty && !cleanTitle.isEmpty {
            return "\(cleanArtist) — \(cleanTitle)"
        }
        if !cleanTitle.isEmpty {
            return cleanTitle
        }
        return fallbackURL.deletingPathExtension().lastPathComponent
    }
}
