import SwiftUI
import UIKit

/// Every icon in the app, as a named Nerd Font code point. Views use these
/// constants through `Icon` / `IconLabel`; no glyphs are written inline.
/// The font is `Resources/SymbolsNerdFontMono-Subset.ttf` (UIAppFonts).
enum Icons {
    static let send         = "\u{f062}"  // nf-fa-arrow_up
    static let arrowDown    = "\u{f063}"  // nf-fa-arrow_down
    static let microphone   = "\u{f130}"  // nf-fa-microphone
    static let micOff       = "\u{f131}"  // nf-fa-microphone_slash
    static let stop         = "\u{f04d}"  // nf-fa-stop
    static let warning      = "\u{f071}"  // nf-fa-triangle_exclamation
    static let question     = "\u{f059}"  // nf-fa-circle_question
    static let settings     = "\u{f013}"  // nf-fa-gear
    static let boxChecked   = "\u{f14a}"  // nf-fa-square_check
    static let box          = "\u{f096}"  // nf-fa-square_o
    static let radioOn      = "\u{f192}"  // nf-fa-dot_circle_o
    static let radioOff     = "\u{f10c}"  // nf-fa-circle_o
    static let mail         = "\u{f0e0}"  // nf-fa-envelope
    static let tools        = "\u{f0ad}"  // nf-fa-wrench
    static let plus         = "\u{f067}"  // nf-fa-plus
    static let terminal     = "\u{f120}"  // nf-fa-terminal
    static let chat         = "\u{f075}"  // nf-fa-comment
    static let chats        = "\u{f086}"  // nf-fa-comments
    static let chevronRight = "\u{f054}"  // nf-fa-chevron_right
    static let chevronDown  = "\u{f078}"  // nf-fa-chevron_down
    static let folder       = "\u{f07c}"  // nf-fa-folder_open
    static let computer     = "\u{f109}"  // nf-fa-laptop
    static let cloud        = "\u{f0c2}"  // nf-fa-cloud
    static let lock         = "\u{f023}"  // nf-fa-lock
    static let code         = "\u{f121}"  // nf-fa-code
    static let heart        = "\u{f004}"  // nf-fa-heart

    /// PostScript name of the bundled subset.
    static let fontName = "SymbolsNFM"

    /// Private Use Area characters only the Nerd Font can draw (shell
    /// prompts are full of them).
    static func isNerdGlyph(_ ch: Character) -> Bool {
        guard let v = ch.unicodeScalars.first?.value else { return false }
        return (0xE000...0xF8FF).contains(v)
    }
}

/// A Nerd Font icon. Decorative by default: give the enclosing control an
/// accessibility label.
struct Icon: View {
    let glyph: String
    var size: CGFloat = 17

    init(_ glyph: String, size: CGFloat = 17) {
        self.glyph = glyph
        self.size = size
    }

    var body: some View {
        Text(verbatim: glyph)
            .font(.custom(Icons.fontName, fixedSize: size))
            .accessibilityHidden(true)
    }
}

/// `Label` with a Nerd Font icon.
struct IconLabel: View {
    let title: String
    let glyph: String

    init(_ title: String, _ glyph: String) {
        self.title = title
        self.glyph = glyph
    }

    var body: some View {
        Label { Text(title) } icon: { Icon(glyph, size: 14) }
    }
}
