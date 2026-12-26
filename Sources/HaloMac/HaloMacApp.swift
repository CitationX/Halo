import AppKit
import HaloUI
import SwiftUI

@main
struct HaloMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var library = LibraryStore()

    var body: some Scene {
        WindowGroup("Halo") {
            ContentView()
                .environmentObject(library)
                .frame(minWidth: 1100, minHeight: 700)
                .task { library.openInitialDrive() }
                .modifier(OpenCalibrationOnLaunch())
        }
        .commands {
            CalibrationCommands()
            CommandGroup(replacing: .newItem) {
                Button("Open Drive…") { library.chooseDrive() }
                    .keyboardShortcut("o")
                Button("Rescan Drive") { library.rescan() }
                    .keyboardShortcut("r")
                    .disabled(library.drive == nil)
            }
        }

        // Window > Camera Calibration: print the QR marker kit, solve the cameras from a marker clip.
        Window("Camera Calibration", id: "calibration") {
            CalibrationWindow()
                .environmentObject(library)
        }
        .defaultSize(width: 1200, height: 760)

        // Halo > Settings… (Cmd-,)
        Settings {
            SettingsView()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when launched with `swift run`, so the window comes to the front with a Dock icon.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}


/// Window > Camera Calibration… (Option-Cmd-C)
struct CalibrationCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    var body: some Commands {
        CommandGroup(after: .windowArrangement) {
            Button("Camera Calibration…") { openWindow(id: "calibration") }
                .keyboardShortcut("c", modifiers: [.command, .option])
        }
    }
}

/// Testing / screenshots: "-HaloOpenCalibration YES" opens the Calibration window at launch.
struct OpenCalibrationOnLaunch: ViewModifier {
    @Environment(\.openWindow) private var openWindow
    func body(content: Content) -> some View {
        content.task {
            if UserDefaults.standard.bool(forKey: "HaloOpenCalibration") {
                try? await Task.sleep(for: .seconds(1.5))
                openWindow(id: "calibration")
            }
        }
    }
}
