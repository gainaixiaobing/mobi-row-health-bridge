import SwiftUI

@main
struct MobiRowWatchApp: App {
    @StateObject private var model = WatchModel()

    var body: some Scene {
        WindowGroup {
            WatchRootView()
                .environmentObject(model)
                .tint(.teal)
        }
    }
}
