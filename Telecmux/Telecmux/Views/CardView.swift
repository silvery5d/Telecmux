import SwiftUI

/// A question or approval the owner can answer here.
struct CardView: View {
    let card: AgentCard
    let model: ChatModel

    private var isSending: Bool { model.cards.sending == card.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Icon(Icons.question, size: 15).foregroundStyle(.orange)
                Text(isApproval ? "Waiting for your approval" : "Waiting for your answer")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if isSending { ProgressView().controlSize(.small) }
            }
            switch card.body {
            case .question(let questions):
                QuestionForm(questions: questions, answers: answers) { given in
                    Task { await model.reply(.answers(given), to: card) }
                }
            case .approval(let approval):
                ApprovalForm(approval: approval) { option in
                    Task { await model.reply(.option(option), to: card) }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 18))
        .disabled(model.cards.sending != nil)
    }

    private var isApproval: Bool {
        if case .approval = card.body { true } else { false }
    }

    private var answers: Binding<[String: QuestionAnswer]> {
        Binding { model.cards.answers[card.id] ?? [:] } set: { model.cards.answers[card.id] = $0 }
    }
}

private struct QuestionForm: View {
    let questions: [AgentCard.Question]
    @Binding var answers: [String: QuestionAnswer]
    let send: ([String: QuestionAnswer]) -> Void

    var body: some View {
        ForEach(questions) { q in
            VStack(alignment: .leading, spacing: 8) {
                if let header = q.header, !header.isEmpty, questions.count > 1 {
                    Text(header).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                MarkdownView(text: q.text)
                if q.multiSelect {
                    Text("Choose any that apply").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(q.options) { option in
                    OptionButton(option: option, multiSelect: q.multiSelect,
                                 selected: answers[q.id]?.optionIDs.contains(option.id) ?? false) {
                        answers[q.id, default: .init()].toggle(option.id, multiSelect: q.multiSelect)
                    }
                }
                if q.allowsText {
                    TextField(q.options.isEmpty ? "Your answer" : "Or write your own", text: text(q), axis: .vertical)
                        .lineLimit(1...6)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
        Button { send(answers) } label: {
            Text(sendLabel).frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .disabled(!questions.canSend(answers))
    }

    private var sendLabel: String {
        let given = questions.filter { !(answers[$0.id]?.isEmpty ?? true) }.count
        return questions.count > 1 && given > 0 && given < questions.count
            ? "Send \(given) of \(questions.count) answers" : "Send answer"
    }

    private func text(_ q: AgentCard.Question) -> Binding<String> {
        Binding { answers[q.id]?.text ?? "" } set: { new in
            // Focusing the field writes the same text back; that is not input.
            guard new != answers[q.id]?.text ?? "" else { return }
            answers[q.id, default: .init()].write(new, multiSelect: q.multiSelect)
        }
    }
}

private struct OptionButton: View {
    let option: AgentCard.Option
    let multiSelect: Bool
    let selected: Bool
    let tap: () -> Void

    var body: some View {
        Button(action: tap) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Icon(glyph, size: 15).foregroundStyle(selected ? Color.accentColor : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.label).fontWeight(.medium)
                    if let detail = option.detail {
                        Text(detail).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(selected ? Color.accentColor.opacity(0.25) : Color.black.opacity(0.3),
                        in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var glyph: String {
        switch (multiSelect, selected) {
        case (true, true):   Icons.boxChecked
        case (true, false):  Icons.box
        case (false, true):  Icons.radioOn
        case (false, false): Icons.radioOff
        }
    }
}

private struct ApprovalForm: View {
    let approval: AgentCard.Approval
    let choose: (String) -> Void

    var body: some View {
        Text(approval.title).fontWeight(.medium)
        ForEach(Array(approval.notes.enumerated()), id: \.offset) { _, note in
            Text(note).font(.footnote).foregroundStyle(.secondary)
        }
        if let content = approval.content {
            // In full, unformatted and above the buttons: nothing is cut,
            // collapsed or hidden by Markdown (such as where a link goes).
            Text(verbatim: content)
                .font(.footnote.monospaced())
                .textSelection(.enabled)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
        } else {
            Text("The full action cannot be shown here, so it can only be allowed in Orca on the Mac.")
                .font(.footnote)
                .foregroundStyle(.orange)
        }
        HStack(spacing: 10) {
            if let deny = approval.deny {
                Button { choose(deny.id) } label: { Text(deny.label).frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered)
            }
            if let allow = approval.allow {
                Button { choose(allow.id) } label: { Text(allow.label).frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
            }
        }
    }
}
