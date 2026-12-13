import Foundation

/// The block structure of a message. Inline styling (bold, code, links) is
/// left to `AttributedString(markdown:)`, which does not do blocks.
enum MarkdownBlock: Equatable {
    case paragraph(String)
    case heading(level: Int, String)
    /// `marker` is "•" or "1."; `indent` counts nesting levels.
    case listItem(marker: String, indent: Int, String)
    case quote(String)
    case code(language: String?, String)
    case table(header: [String], rows: [[String]])
    case rule

    static func parse(_ text: String) -> [MarkdownBlock] {
        var out: [MarkdownBlock] = []
        var para: [String] = []
        func flush() {
            if !para.isEmpty { out.append(.paragraph(para.joined(separator: "\n"))); para = [] }
        }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var i = 0
        while i < lines.count {
            let line = lines[i]
            let t = line.trimmingCharacters(in: .whitespaces)
            i += 1

            if t.hasPrefix("```") || t.hasPrefix("~~~") {
                flush()
                let fence = String(t.prefix(3))
                let lang = t.drop(while: { $0 == "`" || $0 == "~" }).trimmingCharacters(in: .whitespaces)
                var body: [String] = []
                // An unclosed fence (message still streaming) runs to the end.
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
                    body.append(lines[i]); i += 1
                }
                i += 1
                out.append(.code(language: lang.isEmpty ? nil : lang, body.joined(separator: "\n")))
            } else if t.isEmpty {
                flush()
            } else if let m = t.wholeMatch(of: /(#{1,6})\s+(.+?)\s*#*/) {
                flush()
                out.append(.heading(level: m.1.count, String(m.2)))
            } else if t.wholeMatch(of: /(-\s*){3,}|(\*\s*){3,}|(_\s*){3,}/) != nil {
                flush()
                out.append(.rule)
            } else if t.contains("|"), i < lines.count, isTableRule(lines[i]) {
                flush()
                let header = cells(t)
                i += 1
                var rows: [[String]] = []
                while i < lines.count, lines[i].contains("|") {
                    var row = cells(lines[i])
                    row += Array(repeating: "", count: max(0, header.count - row.count))
                    rows.append(Array(row.prefix(header.count)))
                    i += 1
                }
                out.append(.table(header: header, rows: rows))
            } else if let m = line.wholeMatch(of: /(\s*)([-*+]|\d{1,3}[.)])\s+(.*)/) {
                flush()
                let marker = m.2.first!.isNumber ? String(m.2) : "•"
                out.append(.listItem(marker: marker, indent: min(indentWidth(m.1) / 2, 4), String(m.3)))
            } else if t.hasPrefix(">") {
                flush()
                let body = String(t.dropFirst()).trimmingCharacters(in: .whitespaces)
                if case .quote(let prev) = out.last, i >= 2,
                   lines[i - 2].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    out[out.count - 1] = .quote(prev + "\n" + body)
                } else {
                    out.append(.quote(body))
                }
            } else if para.isEmpty, line.first?.isWhitespace == true, i >= 2,
                      !lines[i - 2].trimmingCharacters(in: .whitespaces).isEmpty,
                      case .listItem(let marker, let indent, let body) = out.last {
                // Indented continuation of the list item above.
                out[out.count - 1] = .listItem(marker: marker, indent: indent, body + "\n" + t)
            } else {
                para.append(line)
            }
        }
        flush()
        return out
    }

    private static func indentWidth(_ s: Substring) -> Int {
        s.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
    }

    private static func isTableRule(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        return t.contains("-") && t.contains("|") && t.allSatisfy { "|-: ".contains($0) }
    }

    private static func cells(_ line: String) -> [String] {
        var t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|"), !t.hasSuffix("\\|") { t.removeLast() }
        return t.replacingOccurrences(of: "\\|", with: "\u{1}")
            .components(separatedBy: "|")
            .map { $0.replacingOccurrences(of: "\u{1}", with: "|").trimmingCharacters(in: .whitespaces) }
    }

    // MARK: - inline

    static func inline(_ s: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible)
        guard var a = try? AttributedString(markdown: s, options: options) else { return AttributedString(s) }
        // Orca-internal links (`item:25`, `chat:...`) go nowhere on a phone.
        for run in a.runs {
            if let url = run.link, !["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
                a[run.range].link = nil
            }
        }
        return a
    }

    /// Message text without Markdown marks, for one-line previews. Also
    /// used on text Orca has already flattened and cut mid-markup.
    static func plainText(_ s: String) -> String {
        parse(s).map { block in
            switch block {
            case .paragraph(let t), .heading(_, let t), .listItem(_, _, let t), .quote(let t):
                String(inline(t).characters).replacingOccurrences(of: "**", with: "")
            case .code(_, let t): t
            case .table(let header, _): header.joined(separator: " ")
            case .rule: ""
            }
        }
        .filter { !$0.isEmpty }
        .joined(separator: " ")
    }
}
