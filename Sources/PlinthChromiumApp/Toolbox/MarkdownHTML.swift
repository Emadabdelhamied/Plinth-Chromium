import Foundation

/// An HTML element or text, as `HTMLTree` reads it.
final class HTMLNode {
    let tag: String
    var attributes: [String: String]
    var children: [HTMLNode] = []
    var text: String
    weak var parent: HTMLNode?

    init(tag: String, attributes: [String: String] = [:], text: String = "") {
        self.tag = tag
        self.attributes = attributes
        self.text = text
    }

    var isText: Bool { tag == "#text" }

    /// All the text inside, as written (for code).
    var textContent: String {
        isText ? text : children.map { $0.tag == "br" ? "\n" : $0.textContent }.joined()
    }

    func first(_ tag: String) -> HTMLNode? {
        for child in children {
            if child.tag == tag { return child }
            if let found = child.first(tag) { return found }
        }
        return nil
    }

    func all(_ tag: String) -> [HTMLNode] {
        children.flatMap { ($0.tag == tag ? [$0] : []) + $0.all(tag) }
    }

    func first(where match: (HTMLNode) -> Bool) -> HTMLNode? {
        for child in children {
            if match(child) { return child }
            if let found = child.first(where: match) { return found }
        }
        return nil
    }
}

/// A forgiving HTML reader: it closes what browsers close by themselves (paragraphs, list items, cells),
/// skips what isn't content (scripts, styles, comments), and never fails.
enum HTMLTree {
    static let void: Set<String> = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track",
                                    "wbr", "param", "keygen"]
    /// Elements that end an open paragraph.
    static let closesParagraph: Set<String> = ["address", "article", "aside", "blockquote", "details", "div", "dl", "fieldset",
        "figcaption", "figure", "footer", "form", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr", "main", "nav", "ol", "p", "pre",
        "section", "table", "ul"]
    static let rawText: Set<String> = ["script", "style", "textarea", "title", "noscript", "template", "xmp"]

    static func parse(_ html: String) -> HTMLNode {
        let root = HTMLNode(tag: "#root")
        var stack: [HTMLNode] = [root]
        let b = Array(html.utf8)
        var i = 0
        var pendingText: [UInt8] = []

        func flushText() {
            guard !pendingText.isEmpty else { return }
            let node = HTMLNode(tag: "#text", text: decodeEntities(String(decoding: pendingText, as: UTF8.self)))
            node.parent = stack.last
            stack.last?.children.append(node)
            pendingText.removeAll()
        }
        func starts(_ s: String, at position: Int) -> Bool {
            let w = Array(s.utf8)
            guard position + w.count <= b.count else { return false }
            for k in 0..<w.count where lower(b[position + k]) != w[k] { return false }
            return true
        }
        func closeUpTo(_ names: Set<String>, stopAt: Set<String>) {
            guard let n = stack.lastIndex(where: { names.contains($0.tag) || stopAt.contains($0.tag) }), names.contains(stack[n].tag),
                  n > 0 else { return }
            stack.removeSubrange(n...)
        }

        while i < b.count {
            guard b[i] == UInt8(ascii: "<") else { pendingText.append(b[i]); i += 1; continue }
            if starts("<!--", at: i) {
                flushText()
                var j = i + 4
                while j + 2 < b.count, !(b[j] == UInt8(ascii: "-") && b[j + 1] == UInt8(ascii: "-") && b[j + 2] == UInt8(ascii: ">")) { j += 1 }
                i = min(j + 3, b.count)
                continue
            }
            if i + 1 < b.count, b[i + 1] == UInt8(ascii: "!") || b[i + 1] == UInt8(ascii: "?") {
                flushText()
                while i < b.count, b[i] != UInt8(ascii: ">") { i += 1 }
                i += 1
                continue
            }
            let closing = i + 1 < b.count && b[i + 1] == UInt8(ascii: "/")
            let nameStart = closing ? i + 2 : i + 1
            guard nameStart < b.count, isLetter(b[nameStart]) else { pendingText.append(b[i]); i += 1; continue }
            flushText()
            var j = nameStart
            while j < b.count, isNameByte(b[j]) { j += 1 }
            let name = String(decoding: b[nameStart..<j].map(lower), as: UTF8.self)
            // Attributes, up to the tag's end.
            var attributes: [String: String] = [:]
            var selfClosing = false
            while j < b.count, b[j] != UInt8(ascii: ">") {
                if b[j] == UInt8(ascii: "/") { selfClosing = true; j += 1; continue }
                if isSpace(b[j]) { j += 1; continue }
                selfClosing = false
                let a = j
                while j < b.count, !isSpace(b[j]), b[j] != UInt8(ascii: "="), b[j] != UInt8(ascii: ">"), b[j] != UInt8(ascii: "/") { j += 1 }
                let key = String(decoding: b[a..<j].map(lower), as: UTF8.self)
                while j < b.count, isSpace(b[j]) { j += 1 }
                var value = ""
                if j < b.count, b[j] == UInt8(ascii: "=") {
                    j += 1
                    while j < b.count, isSpace(b[j]) { j += 1 }
                    if j < b.count, b[j] == UInt8(ascii: "\"") || b[j] == UInt8(ascii: "'") {
                        let quote = b[j]
                        let v = j + 1
                        j = v
                        while j < b.count, b[j] != quote { j += 1 }
                        value = String(decoding: b[v..<min(j, b.count)], as: UTF8.self)
                        j += 1
                    } else {
                        let v = j
                        while j < b.count, !isSpace(b[j]), b[j] != UInt8(ascii: ">") { j += 1 }
                        value = String(decoding: b[v..<j], as: UTF8.self)
                    }
                }
                if !key.isEmpty, attributes[key] == nil { attributes[key] = decodeEntities(value) }
            }
            i = j + 1

            if closing {
                if let n = stack.lastIndex(where: { $0.tag == name }), n > 0 { stack.removeSubrange(n...) }
                continue
            }
            // What a browser closes by itself.
            if closesParagraph.contains(name) { closeUpTo(["p"], stopAt: ["button", "td", "th", "li", "blockquote", "div", "#root"]) }
            switch name {
            case "li": closeUpTo(["li"], stopAt: ["ul", "ol", "menu"])
            case "dt", "dd": closeUpTo(["dt", "dd"], stopAt: ["dl"])
            case "td", "th": closeUpTo(["td", "th"], stopAt: ["tr", "table"])
            case "tr": closeUpTo(["tr", "td", "th"], stopAt: ["table", "tbody", "thead", "tfoot"])
            case "thead", "tbody", "tfoot": closeUpTo(["thead", "tbody", "tfoot", "tr", "td", "th"], stopAt: ["table"])
            case "option": closeUpTo(["option"], stopAt: ["select", "datalist"])
            default: break
            }
            let node = HTMLNode(tag: name, attributes: attributes)
            node.parent = stack.last
            stack.last?.children.append(node)
            if rawText.contains(name) {
                // Everything up to its closing tag is text, not markup.
                var k = i
                while k < b.count, !(b[k] == UInt8(ascii: "<") && starts("</" + name, at: k)) { k += 1 }
                node.text = decodeEntities(String(decoding: b[i..<k], as: UTF8.self))
                i = k
                while i < b.count, b[i] != UInt8(ascii: ">") { i += 1 }
                i += 1
                continue
            }
            if !void.contains(name), !selfClosing { stack.append(node) }
        }
        flushText()
        return root
    }

    private static func lower(_ c: UInt8) -> UInt8 { c >= 65 && c <= 90 ? c + 32 : c }
    private static func isLetter(_ c: UInt8) -> Bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) }
    private static func isNameByte(_ c: UInt8) -> Bool { isLetter(c) || (c >= 48 && c <= 57) || c == 45 || c == 58 || c == 95 }
    private static func isSpace(_ c: UInt8) -> Bool { c == 32 || c == 9 || c == 10 || c == 13 || c == 12 }

    static let entities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}", "copy": "©", "reg": "®", "trade": "™",
        "hellip": "…", "mdash": "—", "ndash": "–", "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”", "bull": "•",
        "middot": "·", "times": "×", "divide": "÷", "euro": "€", "pound": "£", "yen": "¥", "cent": "¢", "laquo": "«", "raquo": "»",
        "deg": "°", "plusmn": "±", "para": "¶", "sect": "§", "larr": "←", "rarr": "→", "uarr": "↑", "darr": "↓", "check": "✓",
        "hearts": "♥", "star": "☆", "zwj": "\u{200D}", "zwnj": "\u{200C}", "shy": "", "ensp": " ", "emsp": " ", "thinsp": " ",
    ]

    static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = ""
        var rest = Substring(s)
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            let after = rest[rest.index(after: amp)...]
            guard let semi = after.prefix(12).firstIndex(of: ";") else { out += "&"; rest = after; continue }
            let name = String(after[..<semi])
            var replacement: String?
            if name.hasPrefix("#x") || name.hasPrefix("#X") {
                replacement = UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            } else if name.hasPrefix("#") {
                replacement = UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            } else {
                replacement = entities[name]
            }
            if let replacement { out += replacement; rest = after[after.index(after: semi)...] } else { out += "&"; rest = after }
        }
        return out + rest
    }
}

/// An HTML page as a Markdown document.
struct HTMLToMarkdown {
    let options: MarkdownOptions
    /// Relative links and pictures are made absolute against this.
    let base: URL?

    static let skipped: Set<String> = ["script", "style", "noscript", "template", "head", "svg", "canvas", "iframe", "object",
        "embed", "video", "audio", "map", "button", "input", "select", "textarea", "option", "dialog", "meta", "link", "form"]
    static let containers: Set<String> = ["#root", "html", "body", "div", "section", "article", "main", "header", "footer",
        "nav", "aside", "details", "summary", "address", "fieldset", "center", "span-block", "hgroup", "search"]
    /// Left out with "main content only".
    static let furniture: Set<String> = ["nav", "footer", "aside"]

    func convert(_ html: String) -> MDDocument {
        let root = HTMLTree.parse(html)
        let title = root.first("title").map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        var content: HTMLNode = root.first("body") ?? root
        if options.mainContentOnly {
            let articles = root.all("article")
            if articles.count == 1 { content = articles[0] }
            else if let main = root.first("main") ?? root.first(where: { $0.attributes["role"] == "main" }) { content = main }
        }
        return MDDocument(title: title, blocks: blocks(content))
    }

    func isHidden(_ node: HTMLNode) -> Bool {
        if node.attributes["hidden"] != nil || node.attributes["aria-hidden"] == "true" { return true }
        let style = (node.attributes["style"] ?? "").replacingOccurrences(of: " ", with: "").lowercased()
        return style.contains("display:none") || style.contains("visibility:hidden")
    }

    func blocks(_ node: HTMLNode) -> [MDBlock] {
        var out: [MDBlock] = []
        var inline: [MDInline] = []
        func flush() {
            let t = inline.trimmed
            if !t.isEmpty, !t.plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || t.contains(where: isImage) {
                out.append(.paragraph(t))
            }
            inline = []
        }
        for child in node.children {
            if child.isText { inline.append(.text(collapse(child.text))); continue }
            if Self.skipped.contains(child.tag) || isHidden(child) { continue }
            if options.mainContentOnly, Self.furniture.contains(child.tag) { continue }
            switch child.tag {
            case "h1", "h2", "h3", "h4", "h5", "h6":
                flush()
                let content = inlines(child).trimmed
                if !content.isEmpty { out.append(.heading(Int(child.tag.dropFirst()) ?? 1, content)) }
            case "p":
                flush()
                inline = inlines(child)
                flush()
            case "ul", "ol", "menu":
                flush()
                if let list = list(child) { out.append(list) }
            case "blockquote":
                flush()
                let inner = blocks(child)
                if !inner.isEmpty { out.append(.quote(inner)) }
            case "pre":
                flush()
                out.append(.code(language: language(child), text: child.textContent))
            case "table":
                flush()
                if let table = table(child) { out.append(table) }
            case "hr":
                flush()
                out.append(.rule)
            case "br":
                inline.append(.lineBreak)
            case "figure":
                flush()
                out.append(contentsOf: blocks(child))
            case "figcaption":
                flush()
                let caption = inlines(child).trimmed
                if !caption.isEmpty { out.append(.paragraph([.emphasis(caption)])) }
            case "dl":
                flush()
                for item in child.children where item.tag == "dt" || item.tag == "dd" {
                    let content = inlines(item).trimmed
                    guard !content.isEmpty else { continue }
                    out.append(.paragraph(item.tag == "dt" ? [.strong(content)] : content))
                }
            case "li":
                flush()
                out.append(contentsOf: blocks(child))
            default:
                if Self.containers.contains(child.tag) {
                    flush()
                    out.append(contentsOf: blocks(child))
                } else {
                    // The element itself, not only what's inside it: a link, a picture, bold text.
                    inline.append(contentsOf: inlines(of: [child]))
                }
            }
        }
        flush()
        return out
    }

    func isImage(_ i: MDInline) -> Bool { if case .image = i { true } else { false } }

    func inlines(_ node: HTMLNode) -> [MDInline] { inlines(of: node.children) }

    func inlines(of nodes: [HTMLNode]) -> [MDInline] {
        var out: [MDInline] = []
        for child in nodes {
            if child.isText { out.append(.text(collapse(child.text))); continue }
            if Self.skipped.contains(child.tag) || isHidden(child) { continue }
            switch child.tag {
            case "strong", "b": out.append(.strong(inlines(child)))
            case "em", "i", "cite", "dfn": out.append(.emphasis(inlines(child)))
            case "del", "s", "strike": out.append(.strike(inlines(child)))
            case "code", "kbd", "samp", "tt", "var": out.append(.code(child.textContent.replacingOccurrences(of: "\n", with: " ")))
            case "a":
                let href = child.attributes["href"] ?? ""
                let content = inlines(child)
                if href.isEmpty || href.lowercased().hasPrefix("javascript:") { out.append(contentsOf: content) }
                else { out.append(.link(content, url: resolve(href))) }
            case "img":
                let source = child.attributes["src"] ?? child.attributes["data-src"] ?? ""
                if !source.isEmpty { out.append(.image(alt: child.attributes["alt"] ?? "", source: resolve(source))) }
            case "br": out.append(.lineBreak)
            case "p", "div", "li", "tr", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "pre", "ul", "ol", "section", "article":
                // A block inside text (a cell, a link): its text, on a line of its own.
                let inner = inlines(child).trimmed
                if !inner.isEmpty {
                    if !out.isEmpty { out.append(.lineBreak) }
                    out.append(contentsOf: inner)
                }
            default: out.append(contentsOf: inlines(child))
            }
        }
        return out
    }

    func list(_ node: HTMLNode) -> MDBlock? {
        var items: [[MDBlock]] = []
        for child in node.children where !child.isText {
            if child.tag == "li" {
                items.append(blocks(child))
            } else if child.tag == "ul" || child.tag == "ol", let nested = list(child) {
                // A list straight inside a list belongs to the item before it.
                if items.isEmpty { items.append([]) }
                items[items.count - 1].append(nested)
            }
        }
        items = items.filter { !$0.isEmpty }
        guard !items.isEmpty else { return nil }
        return .list(ordered: node.tag == "ol", start: Int(node.attributes["start"] ?? "") ?? 1, items: items)
    }

    func table(_ node: HTMLNode) -> MDBlock? {
        var rows: [(cells: [[MDInline]], header: Bool, inHead: Bool)] = []
        func collect(_ n: HTMLNode, inHead: Bool) {
            for child in n.children where !child.isText {
                switch child.tag {
                case "thead": collect(child, inHead: true)
                case "tbody", "tfoot": collect(child, inHead: false)
                case "tr":
                    var cells: [[MDInline]] = []
                    var allHeaders = true
                    for cell in child.children where cell.tag == "td" || cell.tag == "th" {
                        if cell.tag == "td" { allHeaders = false }
                        cells.append(inlines(cell).trimmed)
                        let span = Int(cell.attributes["colspan"] ?? "") ?? 1
                        if span > 1 { cells.append(contentsOf: Array(repeating: [], count: min(span - 1, 20))) }
                    }
                    if !cells.isEmpty { rows.append((cells, allHeaders, inHead)) }
                default: break   // captions, colgroups and nested tables aren't rows
                }
            }
        }
        collect(node, inHead: false)
        guard !rows.isEmpty else { return nil }
        var header: [[MDInline]]?
        if let first = rows.first, first.inHead || first.header {
            header = first.cells
            rows.removeFirst()
        }
        return .table(header: header, rows: rows.map(\.cells), alignments: [])
    }

    func language(_ pre: HTMLNode) -> String? {
        for node in [pre] + pre.children.filter({ $0.tag == "code" }) {
            for name in (node.attributes["class"] ?? "").split(separator: " ") {
                for prefix in ["language-", "lang-", "highlight-source-", "highlight-"] where name.hasPrefix(prefix) {
                    return String(name.dropFirst(prefix.count))
                }
            }
            if let lang = node.attributes["data-lang"] ?? node.attributes["data-language"] { return lang }
        }
        return nil
    }

    func resolve(_ link: String) -> String {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("#") || trimmed.hasPrefix("data:") || trimmed.hasPrefix("mailto:") { return trimmed }
        guard let base, let url = URL(string: trimmed, relativeTo: base) else { return trimmed }
        return url.absoluteString
    }

    func collapse(_ text: String) -> String {
        var out = ""
        var space = false
        for c in text {
            if c == " " || c == "\n" || c == "\t" || c == "\r" || c == "\r\n" {
                if !space { out.append(" "); space = true }
            } else {
                out.append(c == "\u{00A0}" ? " " : c)
                space = false
            }
        }
        return out
    }
}
