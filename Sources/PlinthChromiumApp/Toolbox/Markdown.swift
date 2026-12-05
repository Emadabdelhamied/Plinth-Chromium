import Foundation

/// How File to Markdown writes. Kept between launches (Toolbox.swift).
struct MarkdownOptions: Codable, Equatable, Sendable {
    enum HeadingStyle: String, Codable, CaseIterable, Sendable { case atx, setext }
    enum Bullet: String, Codable, CaseIterable, Sendable { case dash = "-", star = "*", plus = "+" }
    enum Emphasis: String, Codable, CaseIterable, Sendable { case star = "*", underscore = "_" }
    enum CodeBlocks: String, Codable, CaseIterable, Sendable { case backticks, tildes, indented }
    enum Links: String, Codable, CaseIterable, Sendable { case inline, reference, textOnly }
    enum Images: String, Codable, CaseIterable, Sendable { case files, dataURI, altText, drop }
    enum Tables: String, Codable, CaseIterable, Sendable { case gfm, html, text }
    enum LineBreaks: String, Codable, CaseIterable, Sendable { case backslash, spaces, html }
    enum PageBreaks: String, Codable, CaseIterable, Sendable { case none, rule, comment }
    enum Delimiter: String, Codable, CaseIterable, Sendable { case auto, comma, semicolon, tab, pipe }
    enum JSONStyle: String, Codable, CaseIterable, Sendable { case codeBlock, table, outline }
    enum TextStyle: String, Codable, CaseIterable, Sendable { case paragraphs, codeBlock }

    var headingStyle: HeadingStyle = .atx
    /// 1: the biggest heading is #. 2 or 3 shift every heading down.
    var topHeadingLevel = 1
    var bullet: Bullet = .dash
    var emphasis: Emphasis = .star
    var codeBlocks: CodeBlocks = .backticks
    var links: Links = .inline
    var images: Images = .files
    var tables: Tables = .gfm
    var lineBreaks: LineBreaks = .backslash
    /// Wrap paragraphs at this many columns (0: don't).
    var wrap = 0
    var frontMatter = false
    var tableOfContents = false
    var escapeText = true
    /// Word, RTF and PDF: bigger text becomes headings.
    var detectHeadings = true
    var pageBreaks: PageBreaks = .none
    /// Web pages: only the article or main part, without navigation and footers.
    var mainContentOnly = true
    var csvHeader = true
    var csvDelimiter: Delimiter = .auto
    var alignNumbers = true
    var jsonStyle: JSONStyle = .codeBlock
    var textStyle: TextStyle = .paragraphs

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = MarkdownOptions()
        func v<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback }
        headingStyle = v(.headingStyle, d.headingStyle)
        topHeadingLevel = v(.topHeadingLevel, d.topHeadingLevel)
        bullet = v(.bullet, d.bullet)
        emphasis = v(.emphasis, d.emphasis)
        codeBlocks = v(.codeBlocks, d.codeBlocks)
        links = v(.links, d.links)
        images = v(.images, d.images)
        tables = v(.tables, d.tables)
        lineBreaks = v(.lineBreaks, d.lineBreaks)
        wrap = v(.wrap, d.wrap)
        frontMatter = v(.frontMatter, d.frontMatter)
        tableOfContents = v(.tableOfContents, d.tableOfContents)
        escapeText = v(.escapeText, d.escapeText)
        detectHeadings = v(.detectHeadings, d.detectHeadings)
        pageBreaks = v(.pageBreaks, d.pageBreaks)
        mainContentOnly = v(.mainContentOnly, d.mainContentOnly)
        csvHeader = v(.csvHeader, d.csvHeader)
        csvDelimiter = v(.csvDelimiter, d.csvDelimiter)
        alignNumbers = v(.alignNumbers, d.alignNumbers)
        jsonStyle = v(.jsonStyle, d.jsonStyle)
        textStyle = v(.textStyle, d.textStyle)
    }
}

// MARK: - The document

/// What every reader makes, and the writer writes: a document as Markdown sees one.
indirect enum MDBlock: Equatable, Sendable {
    case heading(Int, [MDInline])
    case paragraph([MDInline])
    case list(ordered: Bool, start: Int, items: [[MDBlock]])
    case quote([MDBlock])
    case code(language: String?, text: String)
    case table(header: [[MDInline]]?, rows: [[[MDInline]]], alignments: [MDAlignment])
    case rule
    case pageBreak(Int)
    /// Markdown already (a .md file, a notebook's text cells): written as it is.
    case raw(String)
}

enum MDAlignment: Equatable, Sendable { case none, left, centre, right }

indirect enum MDInline: Equatable, Sendable {
    case text(String)
    case strong([MDInline])
    case emphasis([MDInline])
    case strike([MDInline])
    case code(String)
    case link([MDInline], url: String)
    case image(alt: String, source: String)
    case lineBreak

    var plainText: String {
        switch self {
        case .text(let t), .code(let t): t
        case .strong(let c), .emphasis(let c), .strike(let c), .link(let c, _): c.map(\.plainText).joined()
        case .image(let alt, _): alt
        case .lineBreak: " "
        }
    }
}

/// A picture inside a document (Word, RTF), saved beside the Markdown.
struct MDImage: Equatable, Sendable {
    var name: String
    var data: Data
}

struct MDDocument: Equatable, Sendable {
    var title: String?
    var blocks: [MDBlock]
    var images: [MDImage] = []
}

extension Array where Element == MDInline {
    var plainText: String { map(\.plainText).joined() }

    /// Joins neighbouring text and drops empty runs, so the writer doesn't write `****`.
    var tidied: [MDInline] {
        var out: [MDInline] = []
        for item in self {
            switch item {
            case .text(let t) where t.isEmpty: continue
            case .text(let t):
                if case .text(let previous) = out.last { out[out.count - 1] = .text(previous + t) } else { out.append(item) }
            case .strong(let c): let t = c.tidied; if !t.isEmpty { out.append(.strong(t)) }
            case .emphasis(let c): let t = c.tidied; if !t.isEmpty { out.append(.emphasis(t)) }
            case .strike(let c): let t = c.tidied; if !t.isEmpty { out.append(.strike(t)) }
            case .link(let c, let url): out.append(.link(c.tidied, url: url))
            default: out.append(item)
            }
        }
        return out
    }

    /// Without spaces at either end.
    var trimmed: [MDInline] {
        var items = tidied
        while case .lineBreak = items.first { items.removeFirst() }
        while case .lineBreak = items.last { items.removeLast() }
        if case .text(let t) = items.first {
            let s = String(t.drop(while: \.isWhitespace))
            if s.isEmpty { items.removeFirst() } else { items[0] = .text(s) }
        }
        if case .text(let t) = items.last {
            let s = String(t.reversed().drop(while: \.isWhitespace).reversed())
            if s.isEmpty { items.removeLast() } else { items[items.count - 1] = .text(s) }
        }
        return items
    }
}

// MARK: - Writing Markdown

enum MarkdownWriter {
    static func write(_ document: MDDocument, _ options: MarkdownOptions, source: String? = nil, date: Date = Date()) -> String {
        var state = State(options: options)
        var parts: [String] = []
        let blocks = shiftHeadings(document.blocks, top: options.topHeadingLevel)
        if options.frontMatter {
            var lines = ["---"]
            let title = document.title ?? firstHeading(blocks)
            if let title, !title.isEmpty { lines.append("title: \(yamlString(title))") }
            if let source { lines.append("source: \(yamlString(source))") }
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_GB_POSIX")
            f.dateFormat = "yyyy-MM-dd"
            lines.append("converted: \(f.string(from: date))")
            lines.append("---")
            parts.append(lines.joined(separator: "\n"))
        }
        if options.tableOfContents {
            let toc = tableOfContents(blocks, &state)
            if !toc.isEmpty { parts.append(toc) }
        }
        for block in blocks {
            let text = state.block(block, indent: "")
            if !text.isEmpty { parts.append(text) }
        }
        if options.links == .reference, !state.references.isEmpty {
            parts.append(state.references.enumerated().map { "[\($0.offset + 1)]: \($0.element)" }.joined(separator: "\n"))
        }
        var out = parts.joined(separator: "\n\n")
        while out.contains("\n\n\n") { out = out.replacingOccurrences(of: "\n\n\n", with: "\n\n") }
        return out.isEmpty ? "" : out + "\n"
    }

    static func shiftHeadings(_ blocks: [MDBlock], top: Int) -> [MDBlock] {
        let smallest = blocks.compactMap { if case .heading(let l, _) = $0 { l } else { nil } }.min() ?? 1
        let shift = max(1, min(top, 3)) - smallest
        guard shift != 0 else { return blocks }
        return blocks.map { if case .heading(let l, let c) = $0 { .heading(min(6, max(1, l + shift)), c) } else { $0 } }
    }

    static func firstHeading(_ blocks: [MDBlock]) -> String? {
        for case .heading(_, let content) in blocks { return content.plainText }
        return nil
    }

    static func tableOfContents(_ blocks: [MDBlock], _ state: inout State) -> String {
        var slugs: [String: Int] = [:]
        let headings = blocks.compactMap { b -> (Int, String)? in if case .heading(let l, let c) = b { (l, c.plainText) } else { nil } }
        guard headings.count > 1, let top = headings.map(\.0).min() else { return "" }
        var lines: [String] = []
        for (level, text) in headings where level <= top + 2 {
            var slug = githubSlug(text)
            if let n = slugs[slug] { slugs[slug] = n + 1; slug += "-\(n)" } else { slugs[slug] = 1 }
            lines.append(String(repeating: "  ", count: level - top) + "\(state.options.bullet.rawValue) [\(state.escape(text))](#\(slug))")
        }
        return "**Contents**\n\n" + lines.joined(separator: "\n")
    }

    /// GitHub's heading anchors: lower case, punctuation gone, spaces as dashes.
    static func githubSlug(_ text: String) -> String {
        let kept = text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == " " || $0 == "-" || $0 == "_" }
        return String(String.UnicodeScalarView(kept)).replacingOccurrences(of: " ", with: "-")
    }

    static func yamlString(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    struct State {
        let options: MarkdownOptions
        var references: [String] = []

        init(options: MarkdownOptions) { self.options = options }

        mutating func block(_ block: MDBlock, indent: String) -> String {
            switch block {
            case .heading(let level, let content):
                let text = inline(content.trimmed).replacingOccurrences(of: "\n", with: " ")
                if options.headingStyle == .setext, level <= 2 {
                    return text + "\n" + String(repeating: level == 1 ? "=" : "-", count: max(3, text.count))
                }
                return String(repeating: "#", count: level) + " " + text
            case .paragraph(let content):
                let text = inline(content.trimmed)
                return options.wrap > 0 ? wrapped(text, width: options.wrap - indent.count) : text
            case .list(let ordered, let start, let items):
                var lines: [String] = []
                for (n, item) in items.enumerated() {
                    let marker = ordered ? "\(start + n)." : options.bullet.rawValue
                    let pad = String(repeating: " ", count: marker.count + 1)
                    let body = item.map { self.block($0, indent: indent + pad) }.filter { !$0.isEmpty }
                    // A list item's own paragraphs stay together; a nested list follows on the next line.
                    var text = ""
                    for (i, part) in body.enumerated() {
                        let isList = { if case .list = item[min(i, item.count - 1)] { true } else { false } }()
                        text += i == 0 ? part : (isList ? "\n" : "\n\n") + part
                    }
                    let indented = text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
                        .map { $0.offset == 0 ? String($0.element) : ($0.element.isEmpty ? "" : pad + $0.element) }
                        .joined(separator: "\n")
                    lines.append(marker + " " + indented)
                }
                return lines.joined(separator: "\n")
            case .quote(let blocks):
                let inner = blocks.map { self.block($0, indent: indent + "> ") }.filter { !$0.isEmpty }.joined(separator: "\n\n")
                return inner.split(separator: "\n", omittingEmptySubsequences: false).map { $0.isEmpty ? ">" : "> " + $0 }
                    .joined(separator: "\n")
            case .code(let language, let text):
                let body = text.hasSuffix("\n") ? String(text.dropLast()) : text
                switch options.codeBlocks {
                case .indented:
                    return body.split(separator: "\n", omittingEmptySubsequences: false).map { "    " + $0 }.joined(separator: "\n")
                case .backticks, .tildes:
                    let mark: Character = options.codeBlocks == .backticks ? "`" : "~"
                    let longest = longestRun(of: mark, in: body)
                    let fence = String(repeating: mark, count: max(3, longest + 1))
                    return fence + (language ?? "") + "\n" + body + "\n" + fence
                }
            case .table(let header, let rows, let alignments):
                return table(header: header, rows: rows, alignments: alignments)
            case .rule:
                return "---"
            case .raw(let text):
                return text.trimmingCharacters(in: .newlines)
            case .pageBreak(let page):
                switch options.pageBreaks {
                case .none: return ""
                case .rule: return "---"
                case .comment: return "<!-- page \(page) -->"
                }
            }
        }

        mutating func table(header: [[MDInline]]?, rows: [[[MDInline]]], alignments: [MDAlignment]) -> String {
            let columns = max(header?.count ?? 0, rows.map(\.count).max() ?? 0)
            guard columns > 0 else { return "" }
            func pad(_ row: [[MDInline]]) -> [[MDInline]] { row + Array(repeating: [], count: max(0, columns - row.count)) }
            switch options.tables {
            case .html:
                var lines = ["<table>"]
                if let header {
                    lines.append("  <thead><tr>" + pad(header).map { "<th>\(htmlEscape($0.plainText))</th>" }.joined() + "</tr></thead>")
                }
                lines.append("  <tbody>")
                for row in rows { lines.append("    <tr>" + pad(row).map { "<td>\(htmlEscape($0.plainText))</td>" }.joined() + "</tr>") }
                lines.append("  </tbody>")
                lines.append("</table>")
                return lines.joined(separator: "\n")
            case .text:
                let all = ([header].compactMap { $0 } + rows).map { pad($0).map { $0.plainText } }
                return all.map { $0.joined(separator: "\t") }.joined(separator: "\n")
            case .gfm:
                let head = header.map(pad) ?? Array(repeating: [], count: columns)
                let cells = ([head] + rows.map(pad)).map { $0.map { cell($0) } }
                var widths = Array(repeating: 3, count: columns)
                for row in cells { for (i, c) in row.enumerated() { widths[i] = max(widths[i], c.count) } }
                func line(_ row: [String]) -> String {
                    "| " + row.enumerated().map { $0.element.padding(toLength: widths[$0.offset], withPad: " ", startingAt: 0) }
                        .joined(separator: " | ") + " |"
                }
                let rule = "| " + (0..<columns).map { i -> String in
                    let a = i < alignments.count ? alignments[i] : .none
                    let w = widths[i]
                    switch a {
                    case .none: return String(repeating: "-", count: w)
                    case .left: return ":" + String(repeating: "-", count: w - 1)
                    case .right: return String(repeating: "-", count: w - 1) + ":"
                    case .centre: return ":" + String(repeating: "-", count: max(1, w - 2)) + ":"
                    }
                }.joined(separator: " | ") + " |"
                return ([line(cells[0]), rule] + cells.dropFirst().map(line)).joined(separator: "\n")
            }
        }

        mutating func cell(_ content: [MDInline]) -> String {
            inline(content.trimmed).replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: "<br>")
        }

        mutating func inline(_ items: [MDInline]) -> String {
            var out = ""
            for item in items {
                switch item {
                case .text(let t):
                    out += escape(t)
                case .strong(let c):
                    let mark = String(repeating: options.emphasis.rawValue, count: 2)
                    out += wrapEmphasis(inline(c), mark)
                case .emphasis(let c):
                    out += wrapEmphasis(inline(c), options.emphasis.rawValue)
                case .strike(let c):
                    out += wrapEmphasis(inline(c), "~~")
                case .code(let code):
                    let ticks = String(repeating: "`", count: longestRun(of: "`", in: code) + 1)
                    let pad = code.hasPrefix("`") || code.hasSuffix("`") ? " " : ""
                    out += ticks + pad + code + pad + ticks
                case .link(let c, let url):
                    let text = inline(c)
                    if url.isEmpty || options.links == .textOnly { out += text; continue }
                    if text.isEmpty { out += "<\(url)>"; continue }
                    if options.links == .reference {
                        if let n = references.firstIndex(of: url) { out += "[\(text)][\(n + 1)]" } else {
                            references.append(url)
                            out += "[\(text)][\(references.count)]"
                        }
                    } else {
                        out += "[\(text)](\(linkTarget(url)))"
                    }
                case .image(let alt, let source):
                    switch options.images {
                    case .drop: break
                    case .altText: out += escape(alt)
                    case .files, .dataURI: out += "![\(escape(alt))](\(linkTarget(source)))"
                    }
                case .lineBreak:
                    switch options.lineBreaks {
                    case .backslash: out += "\\\n"
                    case .spaces: out += "  \n"
                    case .html: out += "<br>\n"
                    }
                }
            }
            return out
        }

        /// Emphasis can't start or end with a space in Markdown, so the spaces go outside the marks.
        func wrapEmphasis(_ text: String, _ mark: String) -> String {
            let core = text.trimmingCharacters(in: .whitespaces)
            guard !core.isEmpty else { return text }
            let lead = String(text.prefix(while: { $0 == " " })), trail = String(text.reversed().prefix(while: { $0 == " " }))
            return lead + mark + core + mark + trail
        }

        func linkTarget(_ url: String) -> String {
            url.contains(" ") || url.contains("(") || url.contains(")") ? "<\(url)>" : url
        }

        /// Only what Markdown would read as its own: "3.50", "#1" and snake_case stay as they are.
        /// A table cell escapes its pipes itself (`cell`).
        func escape(_ text: String) -> String {
            guard options.escapeText else { return text }
            let chars = Array(text)
            var out = ""
            for (i, c) in chars.enumerated() {
                switch c {
                case "\\", "`", "*", "[", "]", "<": out += "\\" + String(c)
                case "_":
                    // Inside a word it can't start or end emphasis.
                    let before = i > 0 ? chars[i - 1] : " ", after = i + 1 < chars.count ? chars[i + 1] : " "
                    out += (before.isLetter || before.isNumber) && (after.isLetter || after.isNumber) ? "_" : "\\_"
                default: out.append(c)
                }
            }
            // At the start of a line these would make a list item, a heading, a quote or a rule.
            if let range = out.range(of: #"^\d{1,9}[.)](?=\s|$)"#, options: .regularExpression) {
                out.insert("\\", at: out.index(before: range.upperBound))
            } else if out.range(of: #"^(#{1,6}(?=\s|$)|>|[-+](?=\s|$)|-{3,}\s*$|=+\s*$)"#, options: .regularExpression) != nil {
                out = "\\" + out
            }
            return out
        }

        func wrapped(_ text: String, width: Int) -> String {
            guard width > 20 else { return text }
            return text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
                var lines: [String] = []
                var current = ""
                for word in line.split(separator: " ", omittingEmptySubsequences: false) {
                    // A line can't start with "-", "1." or "#": it would become a list item or a heading.
                    let startsBlock = word.range(of: #"^([-+*>]|#{1,6}|\d{1,9}[.)])$"#, options: .regularExpression) != nil
                    if !current.isEmpty, current.count + 1 + word.count > width, !startsBlock {
                        lines.append(current)
                        current = String(word)
                    } else {
                        current += current.isEmpty ? String(word) : " " + word
                    }
                }
                lines.append(current)
                return lines.joined(separator: "\n")
            }.joined(separator: "\n")
        }
    }

    static func longestRun(of mark: Character, in text: String) -> Int {
        var longest = 0, run = 0
        for c in text { if c == mark { run += 1; longest = max(longest, run) } else { run = 0 } }
        return longest
    }

    static func htmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
}

// MARK: - Reading CSV, JSON, text and code

enum MarkdownReaders {
    /// A CSV or TSV file as a table.
    static func csv(_ text: String, _ options: MarkdownOptions, tsv: Bool = false) -> MDDocument {
        let delimiter: Character = tsv ? "\t" : {
            switch options.csvDelimiter {
            case .comma: ","
            case .semicolon: ";"
            case .tab: "\t"
            case .pipe: "|"
            case .auto: guessDelimiter(text)
            }
        }()
        var rows = parseCSV(text, delimiter: delimiter)
        while let last = rows.last, last.allSatisfy(\.isEmpty) { rows.removeLast() }
        guard !rows.isEmpty else { return MDDocument(blocks: []) }
        let header = options.csvHeader ? rows.removeFirst() : nil
        let columns = max(header?.count ?? 0, rows.map(\.count).max() ?? 0)
        var alignments = Array(repeating: MDAlignment.none, count: columns)
        if options.alignNumbers {
            for i in 0..<columns {
                let values = rows.compactMap { i < $0.count ? $0[i].trimmingCharacters(in: .whitespaces) : nil }.filter { !$0.isEmpty }
                if !values.isEmpty, values.allSatisfy(isNumber) { alignments[i] = .right }
            }
        }
        let cells = { (row: [String]) in row.map { [MDInline.text($0)] } }
        return MDDocument(blocks: [.table(header: header.map(cells), rows: rows.map(cells), alignments: alignments)])
    }

    static func guessDelimiter(_ text: String) -> Character {
        let firstLine = text.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? text
        var counts: [Character: Int] = [",": 0, ";": 0, "\t": 0, "|": 0]
        var quoted = false
        for c in firstLine {
            if c == "\"" { quoted.toggle() } else if !quoted, counts[c] != nil { counts[c, default: 0] += 1 }
        }
        return counts.max { $0.value < $1.value || ($0.value == $1.value && $0.key != ",") }.flatMap { $0.value > 0 ? $0.key : nil } ?? ","
    }

    /// RFC 4180: quoted fields, "" for a quote inside one, line breaks inside quotes.
    static func parseCSV(_ text: String, delimiter: Character) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var chars = Array(text)
        if chars.first == "\u{FEFF}" { chars.removeFirst() }
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if quoted {
                if c == "\"" {
                    if i + 1 < chars.count, chars[i + 1] == "\"" { field.append("\""); i += 1 } else { quoted = false }
                } else { field.append(c) }
            } else if c == "\"" && field.isEmpty {
                quoted = true
            } else if c == delimiter {
                row.append(field); field = ""
            } else if c == "\n" || c == "\r\n" || c == "\r" {
                row.append(field); field = ""
                rows.append(row); row = []
            } else {
                field.append(c)
            }
            i += 1
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return rows
    }

    static func isNumber(_ s: String) -> Bool {
        let cleaned = s.replacingOccurrences(of: ",", with: "").replacingOccurrences(of: "%", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "$€£¥ "))
        return Double(cleaned) != nil
    }

    /// JSON as a code block, a table (a list of objects) or a nested list.
    static func json(_ text: String, _ options: MarkdownOptions) throws -> MDDocument {
        let value = try OrderedJSON.parse(text)
        switch options.jsonStyle {
        case .codeBlock:
            return MDDocument(blocks: [.code(language: "json", text: value.text())])
        case .table:
            if case .array(let items) = value {
                let objects = items.compactMap { item -> [OrderedJSON.Member]? in if case .object(let m) = item { m } else { nil } }
                if objects.count == items.count, !objects.isEmpty {
                    var keys: [String] = []
                    for o in objects { for m in o where !keys.contains(m.key) { keys.append(m.key) } }
                    let rows = objects.map { o in keys.map { k in o.first(where: { $0.key == k }).map { jsonCell($0.value) } ?? [] } }
                    return MDDocument(blocks: [.table(header: keys.map { [.text($0)] }, rows: rows, alignments: [])])
                }
            }
            if case .object(let members) = value {
                let rows = members.map { [[MDInline.text($0.key)], jsonCell($0.value)] }
                return MDDocument(blocks: [.table(header: [[.text("Key")], [.text("Value")]], rows: rows, alignments: [])])
            }
            return MDDocument(blocks: [.code(language: "json", text: value.text())])
        case .outline:
            return MDDocument(blocks: outline(value))
        }
    }

    static func jsonCell(_ value: OrderedJSON) -> [MDInline] {
        switch value {
        case .string(let s): [.text(s)]
        case .number(let n): [.text(n)]
        case .bool(let b): [.text(b ? "true" : "false")]
        case .null: []
        default: [.code(value.text(indent: 0))]
        }
    }

    static func outline(_ value: OrderedJSON) -> [MDBlock] {
        switch value {
        case .object(let members):
            return [.list(ordered: false, start: 1, items: members.map { m in
                var item: [MDBlock] = []
                switch m.value {
                case .object, .array:
                    item.append(.paragraph([.strong([.text(m.key)])]))
                    item.append(contentsOf: outline(m.value))
                case .null:
                    item.append(.paragraph([.strong([.text(m.key)]), .text(": "), .code("null")]))
                default:
                    item.append(.paragraph([.strong([.text(m.key)]), .text(": ")] + jsonCell(m.value)))
                }
                return item
            })]
        case .array(let items):
            return [.list(ordered: true, start: 1, items: items.map { item in
                switch item {
                case .object, .array: return outline(item)
                default: return [.paragraph(jsonCell(item))]
                }
            })]
        default:
            return [.paragraph(jsonCell(value))]
        }
    }

    /// Plain text: paragraphs at blank lines (line breaks kept), or the whole text as code.
    static func text(_ text: String, _ options: MarkdownOptions) -> MDDocument {
        if options.textStyle == .codeBlock { return MDDocument(blocks: [.code(language: nil, text: text)]) }
        let normalised = text.replacingOccurrences(of: "\r\n", with: "\n")
        let paragraphs = normalised.components(separatedBy: "\n\n").map { $0.trimmingCharacters(in: .newlines) }.filter { !$0.isEmpty }
        return MDDocument(blocks: paragraphs.map { p in
            let lines = p.split(separator: "\n").map { MDInline.text(String($0)) }
            var inlines: [MDInline] = []
            for (n, line) in lines.enumerated() { if n > 0 { inlines.append(.lineBreak) }; inlines.append(line) }
            return .paragraph(inlines)
        })
    }

    /// Source code, in a block marked with its language.
    static func code(_ text: String, fileExtension: String) -> MDDocument {
        MDDocument(blocks: [.code(language: codeLanguages[fileExtension.lowercased()] ?? fileExtension.lowercased(), text: text)])
    }

    static let codeLanguages: [String: String] = [
        "swift": "swift", "dart": "dart", "js": "javascript", "mjs": "javascript", "cjs": "javascript", "ts": "typescript",
        "tsx": "tsx", "jsx": "jsx", "py": "python", "rb": "ruby", "go": "go", "rs": "rust", "java": "java", "kt": "kotlin",
        "kts": "kotlin", "c": "c", "h": "c", "m": "objectivec", "mm": "objectivec", "cpp": "cpp", "cc": "cpp", "hpp": "cpp",
        "cs": "csharp", "php": "php", "sh": "bash", "zsh": "bash", "bash": "bash", "yaml": "yaml", "yml": "yaml", "toml": "toml",
        "xml": "xml", "plist": "xml", "sql": "sql", "css": "css", "scss": "scss", "gradle": "groovy", "lua": "lua", "r": "r",
        "pl": "perl", "ex": "elixir", "exs": "elixir", "graphql": "graphql", "proto": "protobuf", "dockerfile": "dockerfile",
        "ini": "ini", "conf": "ini", "env": "bash", "arb": "json",
    ]
}
