import AppKit
import Foundation

/// One-click installer for Mixxx's IAC MIDI bridge files (`MixxxVideoBridge.midi.xml` + `.js`),
/// bundled directly inside `MixxxVision.app/Contents/Resources/mixxx-bridge/`.
@MainActor
public enum MixxxBridgeInstaller {
    private static let bridgeFiles = ["MixxxVideoBridge.midi.xml", "MixxxVideoBridge.js"]

    /// Locates bundled bridge files inside `.app/Contents/Resources/mixxx-bridge` or adjacent repo folder.
    public static func bundledBridgeDirectory() -> URL? {
        if let resURL = Bundle.main.resourceURL?.appendingPathComponent("mixxx-bridge", isDirectory: true),
           FileManager.default.fileExists(atPath: resURL.appendingPathComponent("MixxxVideoBridge.js").path) {
            return resURL
        }
        // Fallback when running `swift run` directly during development
        let cwdBridge = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("mixxx-bridge", isDirectory: true)
        if FileManager.default.fileExists(atPath: cwdBridge.appendingPathComponent("MixxxVideoBridge.js").path) {
            return cwdBridge
        }
        return nil
    }

    /// Launches macOS Audio MIDI Setup so users can enable the IAC Driver in one click.
    public static func openAudioMIDISetup() {
        let url = URL(fileURLWithPath: "/System/Applications/Utilities/Audio MIDI Setup.app")
        NSWorkspace.shared.open(url)
    }

    /// Installs both Mixxx bridge files into Mixxx's controllers folder (prompting with NSOpenPanel
    /// pre-navigated to Mixxx's container folder so macOS grants clean write permission).
    public static func installInteractive() -> (success: Bool, message: String) {
        guard let sourceDir = bundledBridgeDirectory() else {
            return (false, "Bundled mixxx-bridge files not found inside MixxxVision.app.")
        }

        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let containerControllers = home.appendingPathComponent(
            "Library/Containers/org.mixxx.mixxx/Data/Library/Application Support/Mixxx/controllers",
            isDirectory: true
        )
        let legacyControllers = home.appendingPathComponent(
            "Library/Application Support/Mixxx/controllers",
            isDirectory: true
        )

        // Try direct copy first if writable (no TCC prompt needed if already authorized or non-sandboxed)
        for dir in [containerControllers, legacyControllers] {
            if fm.fileExists(atPath: dir.path), fm.isWritableFile(atPath: dir.path) {
                if let err = copyBridgeFiles(from: sourceDir, to: dir) {
                    return (false, err)
                }
                return (true, "Installed MixxxVideoBridge to \(dir.path). Restart Mixxx (⌘Q) and enable IAC Driver Bus 1 → MixxxVideoBridge.")
            }
        }

        // Open pre-navigated folder picker so macOS authorizes writing into Mixxx's sandboxed controllers folder
        let panel = NSOpenPanel()
        panel.title = "Select Mixxx's 'controllers' Folder"
        panel.message = "Click 'Install Bridge Here' to install MixxxVideoBridge.midi.xml and MixxxVideoBridge.js into Mixxx."
        panel.prompt = "Install Bridge Here"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true

        if fm.fileExists(atPath: containerControllers.path) {
            panel.directoryURL = containerControllers
        } else if fm.fileExists(atPath: containerControllers.deletingLastPathComponent().path) {
            panel.directoryURL = containerControllers.deletingLastPathComponent()
        } else if fm.fileExists(atPath: legacyControllers.path) {
            panel.directoryURL = legacyControllers
        }

        guard panel.runModal() == .OK, let targetDir = panel.url else {
            return (false, "Installation cancelled.")
        }

        let finalDir: URL
        if targetDir.lastPathComponent.lowercased() == "mixxx" {
            finalDir = targetDir.appendingPathComponent("controllers", isDirectory: true)
            try? fm.createDirectory(at: finalDir, withIntermediateDirectories: true)
        } else {
            finalDir = targetDir
        }

        if let err = copyBridgeFiles(from: sourceDir, to: finalDir) {
            return (false, err)
        }
        return (true, "Installed MixxxVideoBridge! Fully quit & reopen Mixxx (⌘Q), then enable IAC Driver Bus 1 → MixxxVideoBridge (IAC Driver).")
    }

    private static func copyBridgeFiles(from sourceDir: URL, to destDir: URL) -> String? {
        let fm = FileManager.default
        do {
            for name in bridgeFiles {
                let src = sourceDir.appendingPathComponent(name)
                let dst = destDir.appendingPathComponent(name)
                if fm.fileExists(atPath: dst.path) {
                    try fm.removeItem(at: dst)
                }
                try fm.copyItem(at: src, to: dst)
            }
            return nil
        } catch {
            return "Could not copy bridge files: \(error.localizedDescription)"
        }
    }
}
