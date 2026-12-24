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
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Drive…") { library.chooseDrive() }
                    .keyboardShortcut("o")
                Button("Rescan Drive") { library.rescan() }
                    .keyboardShortcut("r")
                    .disabled(library.drive == nil)
            }
        }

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
