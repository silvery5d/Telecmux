import SwiftUI

/// Global app preferences. Modeless surface from the gear icon on the
/// host list. Currently:
///   - voice provider selection
///   - iCloud sync status indicator (read-only)
///   - About modal entry
struct SettingsView: View {
    @Environment(DataStore.self) private var dataStore
    @Environment(\.dismiss) private var dismiss

    @State private var settings = AppSettings.load()
    @State private var showingAbout = false

    var body: some View {
        NavigationStack {
            Form {
                voiceSection
                cloudSection

                Section {
                    Button("About TeleOrca") { showingAbout = true }
                }
            }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: dismiss.callAsFunction)
                }
            }
            .sheet(isPresented: $showingAbout) { AboutView() }
        }
    }

    // MARK: - sections

    private var voiceSection: some View {
        Section {
            Picker("Provider", selection: $settings.voiceProvider) {
                ForEach(VoiceProvider.allCases, id: \.self) { provider in
                    Text(provider.displayLabel).tag(provider)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: settings.voiceProvider) { _, _ in settings.save() }
        } header: {
            Text("Voice input")
        } footer: {
            switch settings.voiceProvider {
            case .none:
                Text("The mic button records and transcribes in the app.")
            case .superWhisper:
                Text("The mic button hands off to Super Whisper. If it isn't installed, the app transcribes instead.")
            }
        }
    }

    private var cloudSection: some View {
        Section {
            HStack(spacing: 10) {
                Icon(Icons.cloud)
                    .foregroundStyle(dataStore.iCloudAvailable ? .green : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(dataStore.iCloudAvailable ? "Syncing via iCloud Drive" : "Local-only storage")
                        .font(.body)
                    Text(dataStore.iCloudAvailable
                         ? "Hosts mirror to every device signed into this Apple ID."
                         : "Sign in to iCloud Drive to share configuration across devices.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("Cross-device sync")
        }
    }
}
