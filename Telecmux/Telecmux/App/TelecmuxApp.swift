import SwiftUI

@main
struct TelecmuxApp: App {
    @State private var dataStore = DataStore()
    @State private var voice = VoiceInputCoordinator()
    @State private var links = HostLinks()
    @Environment(\.scenePhase) private var scenePhase
    // Skip the About sheet when capturing screenshots.
    @State private var showAboutOnLaunch =
        !AboutView.hasSeenAbout
        && ProcessInfo.processInfo.environment["TELEORCA_SCREENSHOT"] == nil

    var body: some Scene {
        WindowGroup {
            HostListView()
                .environment(dataStore)
                .environment(voice)
                .environment(links)
                .preferredColorScheme(.dark)
                .onChange(of: scenePhase) { _, phase in
                    if phase == .background { links.disconnectAll() }
                }
                .onOpenURL(perform: voice.handleCallbackURL)
                .sheet(isPresented: $showAboutOnLaunch, onDismiss: { AboutView.hasSeenAbout = true }) {
                    AboutView()
                }
        }
    }
}
