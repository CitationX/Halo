import HaloUI
import SwiftUI

@main
struct HaloApp: App {
    @StateObject private var library = LibraryStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(library)
                .task { library.openInitialDrive() }
        }
        .onChange(of: scenePhase) { _, phase in
            // Back in the app: the drive may have been plugged in, or unplugged, meanwhile.
            if phase == .active { library.checkDrive() }
        }
    }
}
