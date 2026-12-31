import OwnAppAnalytics
import SwiftUI

@main
struct DemoApp: App {
    init() {
        // xcrun simctl launch <device> <bundle id> -endpoint http://localhost:8080
        let endpoint = UserDefaults.standard.string(forKey: "endpoint") ?? "http://localhost:8080"
        OwnAnalytics.configure(app: "demo", endpoint: URL(string: endpoint)!)
        OwnAnalytics.setUserProperty("trial", forName: "plan")
        // Agrees without a tap, for check-icloud.sh.
        if UserDefaults.standard.bool(forKey: "agree") { OwnAnalytics.setAnalyticsCollectionEnabled(true) }
    }

    var body: some Scene { WindowGroup { HomeView() } }
}

struct HomeView: View {
    @State private var isOn = OwnAnalytics.isAnalyticsCollectionEnabled ?? false
    @State private var user = ""
    @State private var install = ""
    @State private var showsSheet = false

    var body: some View {
        NavigationStack {
            List {
                Section("Agreement") {
                    Toggle("Share how I use the app", isOn: $isOn)
                        .onChange(of: isOn) { OwnAnalytics.setAnalyticsCollectionEnabled(isOn); refresh() }
                    Button("Erase my data", role: .destructive) {
                        OwnAnalytics.deleteData()
                        isOn = false
                        refresh()
                    }
                }
                Section("Screens and events") {
                    NavigationLink("Map") { Text("Map").navigationTitle("Map").ownAnalyticsScreen(name: "map") }
                    Button("Filters") { showsSheet = true }
                    Button("Share") { OwnAnalytics.logEvent("share", parameters: ["format": "gpx"]) }
                }
                Section("Identifiers") {
                    LabeledContent("User", value: user).accessibilityIdentifier("user")
                    LabeledContent("Installation", value: install)
                }
                .font(.footnote.monospaced())
            }
            .navigationTitle("Demo")
            .ownAnalyticsScreen(name: "home")
        }
        .sheet(isPresented: $showsSheet) { Text("Filters").ownAnalyticsScreen(name: "filters") }
        // The check would stop if the iPhone locked itself.
        .onAppear { UIApplication.shared.isIdleTimerDisabled = UserDefaults.standard.bool(forKey: "agree") }
        // iCloud may bring an older identifier at any time.
        .task { while !Task.isCancelled { refresh(); try? await Task.sleep(for: .seconds(1)) } }
    }

    private func refresh() {
        let ids = (OwnAnalytics.userID ?? "none", OwnAnalytics.installID ?? "none")
        // Read with: xcrun devicectl device process launch --console
        if ids != (user, install) { print("user=\(ids.0) install=\(ids.1)"); fflush(stdout) }
        (user, install) = ids
    }
}
