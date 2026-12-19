import SwiftUI

enum MainTab: Hashable {
    case preview
    case navigation
    case settings
}

struct ContentView: View {
    // Default tab: "Dẫn đường"
    @State private var selectedTab: MainTab = .navigation

    var body: some View {
        TabView(selection: $selectedTab) {
            BandPreviewTabView()
                .tabItem {
                    Label("Giao diện", systemImage: "applewatch")
                }
                .tag(MainTab.preview)

            NavigationTabView()
                .tabItem {
                    Label("Dẫn đường", systemImage: "location.north.fill")
                }
                .tag(MainTab.navigation)

            SettingsTabView()
                .tabItem {
                    Label("Cài đặt", systemImage: "gearshape.fill")
                }
                .tag(MainTab.settings)
        }
        .tint(Color(red: 0.14, green: 0.78, blue: 0.42))
    }
}
