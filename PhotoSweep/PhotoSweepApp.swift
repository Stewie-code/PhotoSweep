import SwiftUI

@main
struct PhotoSweepApp: App {
    @StateObject private var store = PhotoLibraryStore()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
        }
    }
}
