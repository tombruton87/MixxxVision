import AppKit
import CoreMedia
import SwiftUI
import VideoToolbox

@main
struct MixxxVideoDeckApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var controller = AppController()

    init() {
        DiagLog.reset()
        // Opt in to Apple's built-in macOS VideoToolbox supplemental decoders for VP9 & AV1 MP4s
        VTRegisterSupplementalVideoDecoderIfAvailable(kCMVideoCodecType_VP9)
        VTRegisterSupplementalVideoDecoderIfAvailable(kCMVideoCodecType_AV1)
        DiagLog.log("Registered VP9 & AV1 supplemental VideoToolbox decoders")
    }

    var body: some Scene {
        WindowGroup("MixxxVision") {
            ControlWindowView(controller: controller)
                .onAppear {
                    appDelegate.controller = controller
                }
        }
        .windowStyle(.titleBar)
        .defaultSize(width: 1180, height: 630)
        .commands {
            CommandMenu("Video Output") {
                Button("Show Program Output Window") {
                    controller.openOutputWindow()
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])

                Button(controller.isOutputFullscreen ? "Exit Borderless Fullscreen" : "Toggle Borderless Fullscreen") {
                    controller.toggleOutputFullscreen()
                }
                .keyboardShortcut("f", modifiers: [.command])

                Button(controller.isBlackoutActive ? "End Master Blackout" : "Master Blackout (Smooth Fade)") {
                    controller.isBlackoutActive.toggle()
                }
                .keyboardShortcut("b", modifiers: [.command])

                Button(controller.overlayConfig.cameraEnabled ? "Turn Live Camera Off" : "Turn Live Camera On") {
                    controller.overlayConfig.cameraEnabled.toggle()
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])

                Button(controller.isRecordingMix ? "Stop Recording Video Mix" : "Record 1080p Video Mix") {
                    controller.toggleRecordMix()
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])

                Button("Auto Video Crossfade") {
                    controller.triggerAutoCrossfade()
                }
                .keyboardShortcut("x", modifiers: [.command, .shift])

                Button(controller.showTelemetryHUD ? "Hide Soundcheck Telemetry HUD" : "Show Soundcheck Telemetry HUD") {
                    controller.showTelemetryHUD.toggle()
                }
                .keyboardShortcut("h", modifiers: [.command, .shift])

                Divider()

                Button("Install Mixxx Bridge Files…") {
                    controller.installMixxxBridge()
                }

                Button("Install Video Scratch Skin…") {
                    controller.installMixxxVideoScratchSkin()
                }

                Button("Show 4-Step Setup Checklist") {
                    controller.refreshSetupChecklistStatus()
                    controller.showSetupChecklist = true
                }

                Divider()

                Button("Export Booth Profile (.json)…") {
                    controller.exportBoothProfile()
                }

                Button("Import Booth Profile (.json)…") {
                    controller.importBoothProfile()
                }

                Button("Check for Updates…") {
                    controller.checkForUpdates()
                }

                Divider()

                Button(controller.showMainGraphicsOverlayPanel ? "Hide Overlays Panel" : "Show Overlays Panel (Logo / Text / Border Fill)") {
                    controller.showMainGraphicsOverlayPanel.toggle()
                }
                .keyboardShortcut("5", modifiers: [.command])

                Button("Toggle Floating Mini-Overlay (Over Fullscreen Mixxx)") {
                    controller.toggleFloatingOverlay()
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])

                Toggle("Pin Main Window Always On Top", isOn: $controller.isMainWindowPinned)

                Button(controller.respectChannelVolumes ? "Unlink Channel Volume Faders" : "Link Channel Volume Faders to Video") {
                    controller.respectChannelVolumes.toggle()
                }
                .keyboardShortcut("l", modifiers: [.command])

                Divider()

                Button("Random Transition Mode") {
                    controller.selectedTransition = .random
                }
                .keyboardShortcut("r", modifiers: [.command])

                Button("Previous Transition") {
                    controller.cycleTransition(step: -1)
                }
                .keyboardShortcut("[", modifiers: [.command])

                Button("Next Transition") {
                    controller.cycleTransition(step: 1)
                }
                .keyboardShortcut("]", modifiers: [.command])

                Divider()

                Button("Transition: Cut") {
                    controller.selectedTransition = .cut
                }
                .keyboardShortcut("1", modifiers: [.command])

                Button("Transition: Dissolve") {
                    controller.selectedTransition = .dissolve
                }
                .keyboardShortcut("2", modifiers: [.command])

                Button("Transition: 3D Cube") {
                    controller.selectedTransition = .cube3D
                }
                .keyboardShortcut("3", modifiers: [.command])

                Button("Toggle Video FX On / Off") {
                    controller.toggleFXEnabled()
                }
                .keyboardShortcut("e", modifiers: [.command])
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var controller: AppController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Ensure the standalone SwiftPM binary activates as a regular foreground macOS GUI app
        NSApp.setActivationPolicy(.regular)
        if let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let iconImage = NSImage(contentsOf: iconURL) {
            NSApp.applicationIconImage = iconImage
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
