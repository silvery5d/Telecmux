import SwiftUI

/// One-line-ish warning above content that is still usable: cause, next
/// step, and the technical text in small print.
struct ErrorBanner: View {
    let error: RemoteBackendError

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Icon(Icons.warning, size: 13)
            VStack(alignment: .leading, spacing: 2) {
                Text(error.message).font(.footnote.weight(.semibold))
                if let problem = error.problem {
                    if problem.cause != error.message { Text(problem.cause).font(.footnote) }
                    Text(problem.nextStep).font(.caption)
                    if !problem.technical.isEmpty {
                        Text(problem.technical).font(.caption2).foregroundStyle(.secondary)
                            .lineLimit(problem.hostKey == nil ? 2 : nil)   // fingerprints must be whole
                    }
                    if let key = problem.hostKey { TrustKeyButton(rejected: key).padding(.top, 4) }
                }
            }
        }
        .foregroundStyle(.orange)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Shown when the first load fails.
struct ConnectionHelp: View {
    let error: RemoteBackendError
    let retry: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                Icon(Icons.warning, size: 40).foregroundStyle(.orange)
                Text(error.problem?.cause ?? error.message)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                Text(error.problem?.nextStep ?? "Check that Orca is installed in Applications and open on the Mac.")
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                Button("Try again", action: retry).buttonStyle(.borderedProminent)
                if let technical = error.problem?.technical {
                    Text(technical)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)
                }
                if let key = error.problem?.hostKey { TrustKeyButton(rejected: key, then: retry) }
            }
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center)
    }
}

/// Lets the owner accept a Mac's new key, after a second look at it.
struct TrustKeyButton: View {
    let rejected: HostKeyRejected
    var then: () -> Void = {}
    @Environment(HostLink.self) private var link: HostLink?
    /// The key as it was when the owner tapped; `rejected` follows every poll.
    @State private var asked: HostKeyRejected?
    @State private var failure: String?

    var body: some View {
        Button("Trust this key") { asked = rejected }
            .buttonStyle(.bordered)
            .confirmationDialog("Trust the key from \(asked?.address ?? "")?",
                                isPresented: Binding(get: { asked != nil }, set: { if !$0 { asked = nil } }),
                                titleVisibility: .visible, presenting: asked) { rejected in
                Button("Trust", role: rejected.saved == nil ? nil : .destructive) {
                    do {
                        try link?.trust(rejected.offered)
                        then()
                    } catch {
                        failure = error.localizedDescription
                    }
                }
            } message: { rejected in
                Text("\(rejected.offered.fingerprint)\n\nFrom then on TeleOrca logs in only to a computer with this key, at every address of this Mac.")
            }
        if let failure { Text(failure).font(.caption) }
    }
}

/// Another address of the Mac answered with a different key while this
/// connection works. Nothing to fix right now, but worth knowing.
struct RejectedKeyNote: View {
    let rejected: HostKeyRejected

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Icon(Icons.warning, size: 13)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(rejected.address) has a different key").font(.footnote.weight(.semibold))
                Text("TeleOrca did not log in there and uses the other address. Away from home this can be someone else's computer; at home, check that the address is right.")
                    .font(.caption)
                Text("Now: \(rejected.offered.fingerprint)").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(.orange)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
