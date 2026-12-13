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
                    Text(problem.technical).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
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
            }
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center)
    }
}
