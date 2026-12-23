import HaloUI
import SwiftUI

@main
struct HaloApp: App {
    @StateObject private var library = LibraryStore()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(library)
                .task { library.openInitialDrive() }
        }
    }
}
