import SwiftUI

@main
struct MobiRowHealthBridgeApp: App {
    @StateObject private var model = RowerModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .tint(.teal)
        }
    }
}

struct RootView: View {
    var body: some View {
        TabView {
            NavigationStack {
                LiveView()
            }
            .tabItem { Label("划船", systemImage: "figure.rower") }

            NavigationStack {
                HistoryView()
            }
            .tabItem { Label("历史", systemImage: "clock.arrow.circlepath") }

            NavigationStack {
                SettingsView()
            }
            .tabItem { Label("设置", systemImage: "gearshape") }
        }
    }
}