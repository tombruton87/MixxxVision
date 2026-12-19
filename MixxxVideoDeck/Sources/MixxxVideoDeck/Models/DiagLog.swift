import Foundation
import os

public enum DiagLog {
    public static let logURL = URL(fileURLWithPath: "/tmp/MixxxVideoDeck.log")
    private static let lock = OSAllocatedUnfairLock()
    private static let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withTime, .withFractionalSeconds]
        return f
    }()

    public static func reset() {
        lock.withLockUnchecked {
            try? "".write(to: logURL, atomically: true, encoding: .utf8)
        }
        log("MixxxVideoDeck session started")
    }

    public static func log(_ message: String) {
        let line = "[\(formatter.string(from: Date()))] \(message)\n"
        lock.withLockUnchecked {
            if let data = line.data(using: .utf8) {
                if FileManager.default.fileExists(atPath: logURL.path),
                   let handle = try? FileHandle(forWritingTo: logURL) {
                    defer { try? handle.close() }
                    _ = try? handle.seekToEnd()
                    try? handle.write(contentsOf: data)
                } else {
                    try? data.write(to: logURL)
                }
            }
        }
    }
}
