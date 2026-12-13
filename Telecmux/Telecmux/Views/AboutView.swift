import SwiftUI

struct AboutView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    ZStack {
                        LinearGradient(
                            colors: [Color(red: 0.30, green: 0.20, blue: 0.60),
                                     Color(red: 0.55, green: 0.30, blue: 0.95)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        Icon(Icons.chats, size: 60)
                            .foregroundStyle(.white)
                    }
                    .frame(width: 128, height: 128)
                    .clipShape(RoundedRectangle(cornerRadius: 28))
                    .padding(.top, 40)

                    Text("TeleOrca")
                        .font(.largeTitle.bold())

                    Text("Chat with your Orca bots from your phone. See who is working, who needs you, and reply.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)

                    Divider()
                        .padding(.horizontal, 32)

                    VStack(alignment: .leading, spacing: 16) {
                        Label {
                            Text("Talks to Orca over SSH using its own CLI — no third party in the loop.")
                        } icon: {
                            Icon(Icons.lock)
                                .foregroundStyle(.green)
                        }

                        Label {
                            Text("Open source so you can audit exactly what runs on your device and how your SSH credentials are handled.")
                        } icon: {
                            Icon(Icons.code, size: 14)
                                .foregroundStyle(.blue)
                        }

                        Label {
                            Text("Built on Telecmux; drives Orca, with cmux still supported per host.")
                        } icon: {
                            Icon(Icons.heart)
                                .foregroundStyle(.pink)
                        }
                    }
                    .font(.subheadline)
                    .padding(.horizontal, 32)

                    Button {
                        dismiss()
                    } label: {
                        Text("Get Started")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(.borderedProminent)
                    .padding(.horizontal, 32)

                    Text("v\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .padding(.bottom, 40)
                }
            }
            .navigationTitle("About")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    static var hasSeenAbout: Bool {
        get { UserDefaults.standard.bool(forKey: "hasSeenAbout") }
        set { UserDefaults.standard.set(newValue, forKey: "hasSeenAbout") }
    }
}
