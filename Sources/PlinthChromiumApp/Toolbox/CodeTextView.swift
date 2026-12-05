import AppKit
import SwiftUI

/// Which colours a code view uses.
enum CodeLanguage {
    case plain, json, dart, markdown, xml
}

/// A text view for code: monospaced, no smart quotes, find bar, coloured by language.
struct CodeTextView: NSViewRepresentable {
    @Binding var text: String
    var language: CodeLanguage
    var editable = true
    var placeholder = ""
    var fontSize: CGFloat = 12.5
    /// Long lines wrap (Markdown) or scroll sideways (code).
    var wraps = false

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasHorizontalScroller = !wraps
        scroll.autohidesScrollers = true
        let view = scroll.documentView as! NSTextView
        view.delegate = context.coordinator
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.usesFindBar = true
        view.isIncrementalSearchingEnabled = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isGrammarCheckingEnabled = false
        view.smartInsertDeleteEnabled = false
        view.drawsBackground = false
        view.textContainerInset = NSSize(width: 10, height: 10)
        view.font = .monospacedSystemFont(ofSize: fontSize, weight: .regular)
        view.textColor = .labelColor
        view.isEditable = editable
        view.isSelectable = true
        if !wraps {
            view.isHorizontallyResizable = true
            view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            view.textContainer?.widthTracksTextView = false
            view.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        }
        view.setAccessibilityLabel(placeholder)
        context.coordinator.view = view
        context.coordinator.set(text, language: language)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        guard let view = coordinator.view else { return }
        view.isEditable = editable
        if view.string != text || coordinator.language != language { coordinator.set(text, language: language) }
        coordinator.placeholderLabel(in: scroll, show: text.isEmpty && !placeholder.isEmpty, text: placeholder)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: CodeTextView
        weak var view: NSTextView?
        var language: CodeLanguage = .plain
        private var placeholder: NSTextField?
        private var pending: DispatchWorkItem?

        init(_ parent: CodeTextView) { self.parent = parent }

        func set(_ text: String, language: CodeLanguage) {
            guard let view else { return }
            self.language = language
            let selection = view.selectedRanges
            view.string = text
            highlight()
            if editable(view), let first = selection.first as? NSRange, NSMaxRange(first) <= (text as NSString).length {
                view.selectedRanges = selection
            }
        }

        private func editable(_ view: NSTextView) -> Bool { view.isEditable }

        func textDidChange(_ notification: Notification) {
            guard let view else { return }
            parent.text = view.string
            // Colours wait for a pause in typing, so long files stay quick.
            pending?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.highlight() }
            pending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
        }

        func highlight() {
            guard let view, let storage = view.textStorage else { return }
            let font = NSFont.monospacedSystemFont(ofSize: parent.fontSize, weight: .regular)
            let full = NSRange(location: 0, length: storage.length)
            storage.beginEditing()
            storage.setAttributes([.font: font, .foregroundColor: NSColor.labelColor], range: full)
            if storage.length < 400_000 { CodeHighlighter.colour(storage, as: language, font: font) }
            storage.endEditing()
        }

        func placeholderLabel(in scroll: NSScrollView, show: Bool, text: String) {
            if placeholder == nil, show {
                let label = NSTextField(labelWithString: text)
                label.font = .systemFont(ofSize: 12.5)
                label.textColor = .tertiaryLabelColor
                label.translatesAutoresizingMaskIntoConstraints = false
                label.maximumNumberOfLines = 3
                label.lineBreakMode = .byWordWrapping
                scroll.addSubview(label)
                NSLayoutConstraint.activate([
                    label.leadingAnchor.constraint(equalTo: scroll.leadingAnchor, constant: 16),
                    label.trailingAnchor.constraint(lessThanOrEqualTo: scroll.trailingAnchor, constant: -16),
                    label.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 11),
                ])
                placeholder = label
            }
            placeholder?.stringValue = text
            placeholder?.isHidden = !show
        }
    }
}

/// Colours by regular expression: quick, and good enough for reading.
enum CodeHighlighter {
    static func dynamic(light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
    }

    static let key = dynamic(light: 0x2F5BEA, dark: 0x93AAFF)
    static let string = dynamic(light: 0x2E7D4F, dark: 0x8FD6A6)
    static let number = dynamic(light: 0xB4541A, dark: 0xFFB98A)
    static let keyword = dynamic(light: 0x8E3FBF, dark: 0xD3A6FF)
    static let type = dynamic(light: 0x1F7A8C, dark: 0x7FD3E0)
    static let comment = NSColor.secondaryLabelColor
    static let annotation = dynamic(light: 0xA0522D, dark: 0xF2B880)

    private static func regex(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: options)
    }

    private static let jsonRules: [(NSRegularExpression, NSColor, Int)] = [
        (regex(#"-?\b\d+(\.\d+)?([eE][+-]?\d+)?\b"#), number, 0),
        (regex(#"\b(true|false|null)\b"#), keyword, 0),
        (regex(#""(?:[^"\\\n]|\\.)*""#), string, 0),
        (regex(#"("(?:[^"\\\n]|\\.)*")\s*:"#), key, 1),
        (regex(#"//[^\n]*|/\*[\s\S]*?\*/"#), comment, 0),
    ]

    private static let dartRules: [(NSRegularExpression, NSColor, Int)] = [
        (regex(#"\b\d+(\.\d+)?\b"#), number, 0),
        (regex(#"\b[A-Z][A-Za-z0-9_]*\b"#), type, 0),
        (regex(#"\b(abstract|as|async|await|break|case|class|const|continue|covariant|default|deferred|do|dynamic|else|enum|export|extends|extension|external|factory|false|final|for|get|if|implements|import|in|is|late|library|mixin|new|null|on|operator|part|required|rethrow|return|sealed|set|show|static|super|switch|this|throw|true|try|typedef|var|void|while|with|yield|int|double|num|bool|String|List|Map|Object|DateTime|Future)\b"#), keyword, 0),
        (regex(#"@[A-Za-z_][A-Za-z0-9_.]*"#), annotation, 0),
        (regex(#"'''[\s\S]*?'''|r?'(?:[^'\\\n]|\\.)*'|r?"(?:[^"\\\n]|\\.)*""#), string, 0),
        (regex(#"//[^\n]*|/\*[\s\S]*?\*/"#), comment, 0),
    ]

    private static let markdownRules: [(NSRegularExpression, NSColor, Int)] = [
        (regex(#"^#{1,6} .*$"#, .anchorsMatchLines), key, 0),
        (regex(#"^.+\n(=+|-+)$"#, .anchorsMatchLines), key, 0),
        (regex(#"(\*\*|__)(?=\S)[^\n]+?(?<=\S)\1"#), keyword, 0),
        (regex(#"`[^`\n]+`"#), string, 0),
        (regex(#"!?\[[^\]\n]*\]\([^)\n]*\)|!?\[[^\]\n]*\]\[\d+\]"#), type, 0),
        (regex(#"^\s*([-*+]|\d+\.) "#, .anchorsMatchLines), number, 0),
        (regex(#"^\|.*\|$"#, .anchorsMatchLines), annotation, 0),
        (regex(#"^(```|~~~)[\s\S]*?^(```|~~~)"#, .anchorsMatchLines), string, 0),
        (regex(#"^---\n[\s\S]*?\n---$"#, .anchorsMatchLines), comment, 0),
        (regex(#"^> .*$"#, .anchorsMatchLines), comment, 0),
    ]

    private static let xmlRules: [(NSRegularExpression, NSColor, Int)] = [
        (regex(#"</?[A-Za-z][\w:.-]*"#), key, 0),
        (regex(#"\s([\w:.-]+)="#), type, 1),
        (regex(#""[^"]*"|'[^']*'"#), string, 0),
        (regex(#"<!--[\s\S]*?-->"#), comment, 0),
    ]

    static func colour(_ storage: NSTextStorage, as language: CodeLanguage, font: NSFont) {
        let rules: [(NSRegularExpression, NSColor, Int)]
        switch language {
        case .plain: return
        case .json: rules = jsonRules
        case .dart: rules = dartRules
        case .markdown: rules = markdownRules
        case .xml: rules = xmlRules
        }
        let text = storage.string
        let full = NSRange(location: 0, length: storage.length)
        for (regex, color, group) in rules {
            regex.enumerateMatches(in: text, range: full) { match, _, _ in
                guard let match else { return }
                let range = match.range(at: group)
                if range.location != NSNotFound { storage.addAttribute(.foregroundColor, value: color, range: range) }
            }
        }
        if language == .markdown {
            let bold = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
            regex(#"^#{1,6} .*$"#, .anchorsMatchLines).enumerateMatches(in: text, range: full) { match, _, _ in
                if let r = match?.range { storage.addAttribute(.font, value: bold, range: r) }
            }
        }
    }
}
