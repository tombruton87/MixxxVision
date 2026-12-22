import AppKit
import Foundation
import UniformTypeIdentifiers

/// Portable Booth Profile export/import (`.mixxxvision.json`) + lightweight GitHub Releases update checker.
public struct BoothProfile: Codable, Sendable {
    public var schemaVersion: Int = 1
    public var exportedAt: Date = Date()
    public var overlayConfig: OverlayConfig
    public var overlayPresets: [OverlayPreset]
    public var vjLoopPads: [VJLoopPad]
    public var vjLoopModeRaw: Int
    public var fallbackVisualizerRaw: Int
    public var avLatencyOffsetMs: Double
    public var eqReactiveEnabled: Bool
    public var beatSyncFXEnabled: Bool
    public var linkChannelFaders: Bool
    public var deck1Zoom: Float
    public var deck2Zoom: Float
    public var deck1Brightness: Float
    public var deck2Brightness: Float
    public var deck1Contrast: Float
    public var deck2Contrast: Float
    public var midiBindings: [String: MIDIBinding]
    public var trackVideoLinks: [TrackVideoLinkStore.LinkEntry]
}

@MainActor
public enum BoothProfileManager {
    public static func exportProfile(_ profile: BoothProfile) -> (success: Bool, message: String) {
        let panel = NSSavePanel()
        panel.title = "Export MixxxVision Booth Profile"
        panel.nameFieldStringValue = "MixxxVision-BoothProfile.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else {
            return (false, "Export cancelled.")
        }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(profile)
            try data.write(to: url, options: .atomic)
            return (true, "Exported Booth Profile to \(url.lastPathComponent).")
        } catch {
            return (false, "Export failed: \(error.localizedDescription)")
        }
    }

    public static func importProfile() -> Result<BoothProfile, Error>? {
        let panel = NSOpenPanel()
        panel.title = "Import MixxxVision Booth Profile"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else {
            return nil
        }
        do {
            let data = try Data(contentsOf: url)
            let decoded = try JSONDecoder().decode(BoothProfile.self, from: data)
            return .success(decoded)
        } catch {
            return .failure(error)
        }
    }

    public struct UpdateCheckResult: Sendable {
        public let currentVersion: String
        public let latestVersion: String
        public let isUpdateAvailable: Bool
        public let releaseURL: URL
    }

    /// Lightweight zero-dependency check against GitHub Releases API.
    public static func checkForUpdates() async -> Result<UpdateCheckResult, Error> {
        let current = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.5.0"
        guard let apiURL = URL(string: "https://api.github.com/repos/tombruton87/MixxxVision/releases/latest") else {
            return .failure(NSError(domain: "MixxxVision.Updater", code: 1))
        }
        var request = URLRequest(url: apiURL)
        request.timeoutInterval = 8
        request.setValue("MixxxVision/\(current)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                throw NSError(domain: "MixxxVision.Updater", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "GitHub API returned HTTP \(http.statusCode)."])
            }
            struct ReleaseJSON: Decodable {
                let tag_name: String
                let html_url: String
            }
            let decoded = try JSONDecoder().decode(ReleaseJSON.self, from: data)
            let latestClean = decoded.tag_name.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
            let isNewer = isVersion(latestClean, newerThan: current)
            let link = URL(string: decoded.html_url) ?? URL(string: "https://github.com/tombruton87/MixxxVision/releases/latest")!
            return .success(UpdateCheckResult(
                currentVersion: current,
                latestVersion: latestClean,
                isUpdateAvailable: isNewer,
                releaseURL: link
            ))
        } catch {
            return .failure(error)
        }
    }

    private static func isVersion(_ a: String, newerThan b: String) -> Bool {
        let pa = a.split(separator: ".").compactMap { Int($0) }
        let pb = b.split(separator: ".").compactMap { Int($0) }
        let n = max(pa.count, pb.count)
        for i in 0..<n {
            let va = i < pa.count ? pa[i] : 0
            let vb = i < pb.count ? pb[i] : 0
            if va != vb { return va > vb }
        }
        return false
    }
}
