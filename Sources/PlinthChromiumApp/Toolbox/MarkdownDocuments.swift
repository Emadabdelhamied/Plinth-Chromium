import AppKit
import PDFKit
import UniformTypeIdentifiers

/// What File to Markdown read, before writing.
struct MarkdownConversion: Sendable {
    var document: MDDocument
    /// "Word document", "PDF"… for the window.
    var kind: String
    /// The file's name without its extension: the Markdown file's name, and its pictures folder's.
    var name: String
    var source: String?
}

/// Every file File to Markdown reads, by extension.
enum FileToMarkdown {
    enum Failure: LocalizedError {
        case unsupported(String)
        case unreadable(String)

        var errorDescription: String? {
            switch self {
            case .unsupported(let ext):
                ext.isEmpty ? "Lintel can't read this kind of file." :
                    ["xlsx", "xls", "numbers", "ods"].contains(ext) ? "Spreadsheets aren't read directly. Save it as CSV first." :
                    ["pptx", "ppt", "key", "pages"].contains(ext) ? "Lintel can't read .\(ext) files. Export it as PDF or Word first." :
                    "Lintel can't read .\(ext) files."
            case .unreadable(let why): why
            }
        }
    }

    static let documentTypes: [String: (NSAttributedString.DocumentType, String)] = [
        "docx": (.officeOpenXML, "Word document"), "docm": (.officeOpenXML, "Word document"), "doc": (.docFormat, "Word document"),
        "rtf": (.rtf, "Rich text"), "rtfd": (.rtfd, "Rich text with pictures"), "odt": (.openDocument, "OpenDocument text"),
        "webarchive": (.webArchive, "Web archive"),
    ]
    static let htmlExtensions: Set<String> = ["html", "htm", "xhtml", "shtml"]
    static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd"]
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "svg", "tiff", "bmp"]

    /// For the open panel.
    static var readableTypes: [UTType] {
        let extensions = Array(documentTypes.keys) + Array(htmlExtensions) + Array(markdownExtensions) + Array(imageExtensions)
            + ["pdf", "csv", "tsv", "tab", "json", "ipynb", "txt", "text", "log"] + Array(MarkdownReaders.codeLanguages.keys)
        return [.pdf, .rtf, .rtfd, .html, .plainText, .commaSeparatedText, .json, .sourceCode, .image]
            + extensions.compactMap { UTType(filenameExtension: $0) }
    }

    static func convert(_ url: URL, _ options: MarkdownOptions) throws -> MarkdownConversion {
        let ext = url.pathExtension.lowercased()
        let name = url.deletingPathExtension().lastPathComponent
        let folder = imageFolder(for: name)
        func done(_ document: MDDocument, _ kind: String) -> MarkdownConversion {
            MarkdownConversion(document: document, kind: kind, name: name, source: url.lastPathComponent)
        }
        if let (type, kind) = documentTypes[ext] {
            var attributes: NSDictionary?
            let text: NSAttributedString
            do {
                text = try NSAttributedString(url: url, options: [.documentType: type], documentAttributes: &attributes)
            } catch {
                throw Failure.unreadable("Lintel couldn't open this \(kind.lowercased()). \(error.localizedDescription)")
            }
            var document = AttributedReader(options: options, imageFolder: folder).document(text)
            if let title = attributes?[NSAttributedString.DocumentAttributeKey.title] as? String, !title.isEmpty { document.title = title }
            return done(document, kind)
        }
        if ext == "pdf" {
            guard let pdf = PDFDocument(url: url) else { throw Failure.unreadable("Lintel couldn't open this PDF.") }
            if pdf.isLocked { throw Failure.unreadable("This PDF is locked with a password.") }
            var document = PDFReader(options: options).document(pdf)
            if let title = pdf.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, !title.isEmpty { document.title = title }
            if document.blocks.isEmpty {
                throw Failure.unreadable("This PDF has no text to read. It may be scanned pictures of pages.")
            }
            return done(document, "PDF")
        }
        if imageExtensions.contains(ext) {
            guard let data = try? Data(contentsOf: url) else { throw Failure.unreadable("Lintel couldn't read this picture.") }
            var images: [MDImage] = []
            let source = imageSource(name: url.lastPathComponent, data: data, options: options, folder: folder, into: &images)
            let blocks: [MDBlock] = source.map { [.paragraph([.image(alt: name, source: $0)])] } ?? []
            return done(MDDocument(title: nil, blocks: blocks, images: images), "Picture")
        }
        let text = try readText(url)
        if htmlExtensions.contains(ext) {
            return done(HTMLToMarkdown(options: options, base: url).convert(text), "Web page")
        }
        switch ext {
        case _ where markdownExtensions.contains(ext): return done(MDDocument(blocks: [.raw(text)]), "Markdown")
        case "csv": return done(MarkdownReaders.csv(text, options), "CSV")
        case "tsv", "tab": return done(MarkdownReaders.csv(text, options, tsv: true), "Tab-separated values")
        case "json", "geojson", "arb":
            do { return done(try MarkdownReaders.json(text, options), "JSON") } catch let error as JSONParseError {
                throw Failure.unreadable("This isn't valid JSON: \(error.message) (line \(error.line), column \(error.column)).")
            }
        case "ipynb": return done(try notebook(text), "Jupyter notebook")
        case "txt", "text", "log", "": return done(MarkdownReaders.text(text, options), "Text")
        default:
            if MarkdownReaders.codeLanguages[ext] != nil { return done(MarkdownReaders.code(text, fileExtension: ext), "Source code") }
            if text.contains("\u{0}") { throw Failure.unsupported(ext) }
            return done(MarkdownReaders.text(text, options), "Text")
        }
    }

    static func convert(html: String, base: URL?, _ options: MarkdownOptions) -> MarkdownConversion {
        let document = HTMLToMarkdown(options: options, base: base).convert(html)
        let name = document.title.map(sanitisedName) ?? base?.host() ?? "Page"
        return MarkdownConversion(document: document, kind: "Web page", name: name, source: base?.absoluteString)
    }

    static func convert(attributed: NSAttributedString, _ options: MarkdownOptions) -> MarkdownConversion {
        MarkdownConversion(document: AttributedReader(options: options, imageFolder: imageFolder(for: "Pasted")).document(attributed),
                           kind: "Rich text", name: "Pasted", source: nil)
    }

    static func imageFolder(for name: String) -> String { sanitisedName(name) + "-images" }

    static func sanitisedName(_ name: String) -> String {
        let cleaned = name.map { "/:\\?%*|\"<>".contains($0) ? "-" : $0 }
        let s = String(cleaned).trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? "Document" : String(s.prefix(80))
    }

    /// UTF-8 first, then whatever Foundation guesses, then Latin-1, which always reads.
    static func readText(_ url: URL) throws -> String {
        guard let data = try? Data(contentsOf: url) else { throw Failure.unreadable("Lintel couldn't read this file.") }
        if let s = String(data: data, encoding: .utf8) { return s }
        var encoding: UInt = 0
        if let s = try? NSString(contentsOf: url, usedEncoding: &encoding) { return s as String }
        return String(decoding: data, as: UTF8.self)
    }

    /// Where a picture goes: a file beside the Markdown, inside the text, or nowhere.
    static func imageSource(name: String, data: Data, options: MarkdownOptions, folder: String, into images: inout [MDImage]) -> String? {
        switch options.images {
        case .drop: return nil
        case .altText: return ""
        case .dataURI:
            let ext = (name as NSString).pathExtension.lowercased()
            let mime = UTType(filenameExtension: ext)?.preferredMIMEType ?? "image/png"
            return "data:\(mime);base64,\(data.base64EncodedString())"
        case .files:
            var file = sanitisedName(name)
            if images.contains(where: { $0.name == file }) {
                let stem = (file as NSString).deletingPathExtension, ext = (file as NSString).pathExtension
                var n = 2
                while images.contains(where: { $0.name == "\(stem)-\(n).\(ext)" }) { n += 1 }
                file = "\(stem)-\(n).\(ext)"
            }
            images.append(MDImage(name: file, data: data))
            return folder + "/" + file
        }
    }

    /// A Jupyter notebook: its text cells as they are, its code in blocks, and what the code printed.
    static func notebook(_ text: String) throws -> MDDocument {
        guard let root = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let cells = root["cells"] as? [[String: Any]] else {
            throw Failure.unreadable("This isn't a Jupyter notebook Lintel can read.")
        }
        let metadata = root["metadata"] as? [String: Any]
        let language = ((metadata?["kernelspec"] as? [String: Any])?["language"] as? String)
            ?? ((metadata?["language_info"] as? [String: Any])?["name"] as? String) ?? "python"
        func joined(_ value: Any?) -> String {
            if let lines = value as? [String] { return lines.joined() }
            return value as? String ?? ""
        }
        var blocks: [MDBlock] = []
        for cell in cells {
            let source = joined(cell["source"])
            switch cell["cell_type"] as? String {
            case "markdown", "raw":
                if !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { blocks.append(.raw(source)) }
            case "code":
                if !source.isEmpty { blocks.append(.code(language: language, text: source)) }
                for output in cell["outputs"] as? [[String: Any]] ?? [] {
                    let data = output["data"] as? [String: Any]
                    let printed = joined(output["text"] ?? data?["text/plain"])
                    if !printed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { blocks.append(.code(language: "text", text: printed)) }
                }
            default: break
            }
        }
        return MDDocument(blocks: blocks)
    }
}

// MARK: - Lists from flat items

/// A list item before nesting: Word and PDF give lists as a run of paragraphs, each with a depth.
struct FlatListItem {
    var level: Int
    var ordered: Bool
    var start: Int
    var content: [MDInline]

    static func lists(_ items: [FlatListItem]) -> [MDBlock] {
        var blocks: [MDBlock] = []
        var i = 0
        while i < items.count { blocks.append(list(items, &i)) }
        return blocks
    }

    private static func list(_ items: [FlatListItem], _ i: inout Int) -> MDBlock {
        let level = items[i].level, ordered = items[i].ordered, start = items[i].start
        var entries: [[MDBlock]] = []
        while i < items.count, items[i].level >= level {
            if items[i].level == level {
                if items[i].ordered != ordered, !entries.isEmpty { break }
                entries.append([.paragraph(items[i].content)])
                i += 1
            } else {
                let nested = list(items, &i)
                if entries.isEmpty { entries.append([]) }
                entries[entries.count - 1].append(nested)
            }
        }
        return .list(ordered: ordered, start: start, items: entries)
    }
}

/// Bigger text as headings: the body size is the size most of the text has; each bigger size is a level.
struct HeadingSizes {
    let body: CGFloat
    let levels: [CGFloat]

    init(sizes: [CGFloat: Int], candidates: [CGFloat]) {
        let usual = sizes.max { $0.value < $1.value }?.key ?? 12
        body = usual
        let bigger = Set(candidates.filter { $0 >= usual * 1.12 && $0 >= usual + 1.5 }.map { ($0 * 2).rounded() / 2 })
        levels = Array(bigger.sorted(by: >).prefix(5))
    }

    func level(_ size: CGFloat) -> Int? {
        let rounded = (size * 2).rounded() / 2
        return levels.firstIndex(of: rounded).map { $0 + 1 }
    }

    /// A short line all in bold at body size: one level below the smallest bigger size.
    var boldLevel: Int { min(6, levels.count + 1) }
}

// MARK: - Word, RTF and OpenDocument

struct AttributedReader {
    let options: MarkdownOptions
    let imageFolder: String

    private struct Run: Equatable {
        var text: String
        var bold = false, italic = false, mono = false, strike = false
        var link: String?
        var image: String??   // nil: text; .some(nil): a picture left out
        var alt = ""

        func sameStyle(_ other: Run) -> Bool {
            bold == other.bold && italic == other.italic && mono == other.mono && strike == other.strike && link == other.link
                && image == nil && other.image == nil
        }
    }

    private struct Paragraph {
        var runs: [Run]
        var size: CGFloat
        var allBold: Bool
        var allMono: Bool
        var lists: [NSTextList]
        var cell: (table: NSTextTable, row: Int, column: Int)?
        var text: String
        var pageBreak: Bool
        /// A list written as text ("\t•\tItem"), as RTF and some Word files keep them.
        var marked: (ordered: Bool, start: Int, level: Int)? = nil

        /// Short and all bold: maybe a heading.
        var isBoldLine: Bool {
            allBold && lists.isEmpty && cell == nil && marked == nil && text.count <= 100
                && !text.hasSuffix(".") && !text.hasSuffix(",") && !text.hasSuffix(";")
        }
    }

    func document(_ text: NSAttributedString) -> MDDocument {
        var images: [MDImage] = []
        var paragraphs: [Paragraph] = []
        var sizes: [CGFloat: Int] = [:]
        let ns = text.string as NSString
        var location = 0
        while location <= ns.length {
            if location == ns.length, location > 0 { break }
            let full = ns.paragraphRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(full) > location ? NSMaxRange(full) : ns.length + 1
            // Without the paragraph's own line ending.
            var range = full
            while range.length > 0, let last = Unicode.Scalar(ns.character(at: NSMaxRange(range) - 1)),
                  ["\n", "\r", "\u{2029}"].contains(Character(last)) { range.length -= 1 }
            let style = range.location < text.length
                ? text.attribute(.paragraphStyle, at: full.location, effectiveRange: nil) as? NSParagraphStyle : nil
            let lists = style?.textLists ?? []
            var cell: (NSTextTable, Int, Int)?
            if let block = style?.textBlocks.compactMap({ $0 as? NSTextTableBlock }).first {
                cell = (block.table, block.startingRow, block.startingColumn)
            }
            // List markers are part of the text ("\t•\t"): Markdown writes its own.
            var marked: (ordered: Bool, start: Int, level: Int)?
            if !lists.isEmpty {
                let s = ns.substring(with: range) as NSString
                let marker = s.range(of: #"^\t?[^\t\n]{0,16}\t"#, options: .regularExpression)
                if marker.location != NSNotFound { range.location += marker.length; range.length -= marker.length }
            } else if cell == nil {
                let s = ns.substring(with: range) as NSString
                let marker = s.range(of: #"^\t*([•◦▪▫‣⁃●○■□–·*-]|\d{1,3}[.)]?|[a-zA-Z][.)])\t"#, options: .regularExpression)
                if marker.location != NSNotFound {
                    let token = s.substring(with: marker).trimmingCharacters(in: CharacterSet(charactersIn: "\t.)"))
                    let number = Int(token)
                    let ordered = number != nil || token.first?.isLetter == true
                    let level = max(1, Int(((style?.headIndent ?? 0) / 36).rounded()))
                    marked = (ordered, number ?? 1, level)
                    range.location += marker.length
                    range.length -= marker.length
                }
            }
            let plain = ns.substring(with: range)
            if plain == "\u{000C}" || plain.trimmingCharacters(in: .whitespaces) == "\u{000C}" {
                paragraphs.append(Paragraph(runs: [], size: 0, allBold: false, allMono: false, lists: [], cell: nil, text: "", pageBreak: true))
                continue
            }
            var runs: [Run] = []
            var maxSize: CGFloat = 0
            var allBold = true, allMono = true, any = false
            text.enumerateAttributes(in: range) { attributes, r, _ in
                let piece = ns.substring(with: r)
                let font = attributes[.font] as? NSFont
                let traits = font?.fontDescriptor.symbolicTraits ?? []
                var run = Run(text: piece)
                run.bold = traits.contains(.bold)
                run.italic = traits.contains(.italic)
                run.mono = font.map(isMonospaced) ?? false
                run.strike = (attributes[.strikethroughStyle] as? Int ?? 0) != 0
                if let url = attributes[.link] as? URL { run.link = url.absoluteString }
                else if let s = attributes[.link] as? String { run.link = s }
                if let attachment = attributes[.attachment] as? NSTextAttachment {
                    let (source, alt) = picture(attachment, &images)
                    run.image = .some(source)
                    run.alt = alt
                    run.text = ""
                }
                let visible = piece.trimmingCharacters(in: .whitespacesAndNewlines)
                if !visible.isEmpty, run.image == nil {
                    any = true
                    if !run.bold { allBold = false }
                    if !run.mono { allMono = false }
                    if let size = font?.pointSize {
                        maxSize = max(maxSize, size)
                        sizes[(size * 2).rounded() / 2, default: 0] += visible.count
                    }
                }
                runs.append(run)
            }
            paragraphs.append(Paragraph(runs: runs, size: maxSize, allBold: any && allBold, allMono: any && allMono, lists: lists,
                                        cell: cell.map { (table: $0.0, row: $0.1, column: $0.2) },
                                        text: plain.trimmingCharacters(in: .whitespacesAndNewlines), pageBreak: false, marked: marked))
        }

        let headings = HeadingSizes(sizes: sizes, candidates: paragraphs.filter { $0.lists.isEmpty && $0.cell == nil && $0.text.count <= 200 }
            .map(\.size))
        var blocks: [MDBlock] = []
        var listItems: [FlatListItem] = []
        var code: [String] = []
        var tableCells: [(row: Int, column: Int, content: [MDInline])] = []
        var table: NSTextTable?
        var pages = 1

        func flushList() { blocks.append(contentsOf: FlatListItem.lists(listItems)); listItems = [] }
        func flushCode() {
            while code.last?.isEmpty == true { code.removeLast() }
            if !code.isEmpty { blocks.append(.code(language: nil, text: code.joined(separator: "\n"))) }
            code = []
        }
        func flushTable() {
            defer { tableCells = []; table = nil }
            guard !tableCells.isEmpty else { return }
            let rows = (tableCells.map(\.row).max() ?? 0) + 1, columns = (tableCells.map(\.column).max() ?? 0) + 1
            var grid = Array(repeating: Array(repeating: [MDInline](), count: columns), count: rows)
            for c in tableCells {
                if !grid[c.row][c.column].isEmpty { grid[c.row][c.column].append(.lineBreak) }
                grid[c.row][c.column].append(contentsOf: c.content)
            }
            grid.removeAll { $0.allSatisfy(\.isEmpty) }
            guard !grid.isEmpty else { return }
            blocks.append(.table(header: grid.count > 1 ? grid[0] : nil, rows: grid.count > 1 ? Array(grid.dropFirst()) : grid, alignments: []))
        }
        func flushAll() { flushList(); flushCode(); flushTable() }

        for (n, p) in paragraphs.enumerated() {
            if p.pageBreak {
                flushAll()
                pages += 1
                blocks.append(.pageBreak(pages))
                continue
            }
            if let cell = p.cell {
                if let t = table, t !== cell.table { flushTable() }
                flushList(); flushCode()
                table = cell.table
                tableCells.append((cell.row, cell.column, inlines(p.runs, whole: p)))
                continue
            }
            if table != nil { flushTable() }
            if p.text.isEmpty && !p.runs.contains(where: { $0.image != nil }) {
                // A blank line inside code stays in the code.
                if !code.isEmpty, paragraphs[(n + 1)...].first(where: { !$0.text.isEmpty })?.allMono == true { code.append("") }
                else { flushCode() }
                continue
            }
            if let marked = p.marked {
                flushCode()
                listItems.append(FlatListItem(level: marked.level, ordered: marked.ordered, start: marked.start,
                                              content: inlines(p.runs, whole: p)))
                continue
            }
            if !p.lists.isEmpty {
                flushCode()
                let list = p.lists.last!
                let format = list.markerFormat.rawValue
                let ordered = ["decimal", "alpha", "roman", "octal", "hex"].contains { format.contains($0) }
                listItems.append(FlatListItem(level: p.lists.count, ordered: ordered, start: max(1, list.startingItemNumber),
                                              content: inlines(p.runs, whole: p)))
                continue
            }
            flushList()
            if p.allMono, !p.runs.contains(where: { $0.image != nil }) {
                code.append(p.runs.map(\.text).joined().replacingOccurrences(of: "\u{2028}", with: "\n"))
                continue
            }
            flushCode()
            if options.detectHeadings, p.text.count <= 200 {
                if let level = headings.level(p.size) {
                    blocks.append(.heading(level, inlines(p.runs, whole: p, heading: true)))
                    continue
                }
                // Not when the bold lines come in a run: those are labels or a flattened table's header.
                let previous = paragraphs[..<n].last(where: { !$0.text.isEmpty })
                let next = paragraphs[(n + 1)...].first(where: { !$0.text.isEmpty })
                if p.isBoldLine, p.text.count >= 3, p.text.contains(where: \.isLetter), previous?.isBoldLine != true, next?.isBoldLine != true {
                    blocks.append(.heading(headings.boldLevel, inlines(p.runs, whole: p, heading: true)))
                    continue
                }
            }
            blocks.append(.paragraph(inlines(p.runs, whole: p)))
        }
        flushAll()
        return MDDocument(title: nil, blocks: blocks, images: images)
    }

    private func isMonospaced(_ font: NSFont) -> Bool {
        if font.isFixedPitch { return true }
        let name = (font.familyName ?? font.fontName).lowercased()
        return ["mono", "courier", "menlo", "consolas", "monaco", "code"].contains { name.contains($0) }
    }

    private func picture(_ attachment: NSTextAttachment, _ images: inout [MDImage]) -> (String?, String) {
        var data = attachment.fileWrapper?.regularFileContents ?? attachment.contents
        var name = attachment.fileWrapper?.preferredFilename ?? attachment.fileWrapper?.filename ?? ""
        if data == nil || name.isEmpty || (name as NSString).pathExtension.isEmpty,
           let image = attachment.image ?? attachment.fileWrapper.flatMap({ $0.regularFileContents }).flatMap(NSImage.init(data:)),
           let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            data = png
            name = "image-\(images.count + 1).png"
        }
        let alt = (name as NSString).deletingPathExtension
        guard let data else { return (nil, alt) }
        return (FileToMarkdown.imageSource(name: name, data: data, options: options, folder: imageFolder, into: &images), alt)
    }

    /// A paragraph's runs as Markdown: runs with the same style joined, so bold text is one `**…**`.
    private func inlines(_ runs: [Run], whole p: Paragraph, heading: Bool = false) -> [MDInline] {
        var merged: [Run] = []
        for var run in runs {
            if run.image == nil, run.text.trimmingCharacters(in: .whitespaces).isEmpty, let last = merged.last, last.image == nil {
                // Spaces take the style of the text before them.
                run.bold = last.bold; run.italic = last.italic; run.mono = last.mono; run.strike = last.strike; run.link = last.link
            }
            if let last = merged.last, last.sameStyle(run) { merged[merged.count - 1].text += run.text } else { merged.append(run) }
        }
        var out: [MDInline] = []
        for run in merged {
            if let image = run.image {
                if let source = image { out.append(.image(alt: run.alt, source: source)) }
                continue
            }
            var parts: [MDInline] = []
            for (n, line) in run.text.components(separatedBy: CharacterSet(charactersIn: "\u{2028}\u{000B}")).enumerated() {
                if n > 0 { parts.append(.lineBreak) }
                if !line.isEmpty { parts.append(.text(line.replacingOccurrences(of: "\t", with: " "))) }
            }
            if run.mono, !p.allMono { parts = [.code(run.text.replacingOccurrences(of: "\u{2028}", with: " "))] }
            if run.strike { parts = [.strike(parts)] }
            if run.italic, !heading { parts = [.emphasis(parts)] }
            if run.bold, !heading, !(p.allBold && heading) { parts = [.strong(parts)] }
            if let link = run.link { parts = [.link(parts, url: link)] }
            out.append(contentsOf: parts)
        }
        return out.trimmed
    }
}

// MARK: - PDF

/// PDFs keep no paragraphs or headings, only lines on pages; this rebuilds them from where lines sit and how big they are.
struct PDFReader {
    let options: MarkdownOptions

    struct Line {
        var text: String
        var size: CGFloat
        var bold: Bool
        var mono: Bool
        var top: CGFloat
        var bottom: CGFloat
        var left: CGFloat
    }

    func document(_ pdf: PDFDocument) -> MDDocument {
        var pages: [[Line]] = []
        for i in 0..<pdf.pageCount {
            guard let page = pdf.page(at: i) else { pages.append([]); continue }
            pages.append(lines(page))
        }
        pages = withoutRunningHeads(pages)
        var sizes: [CGFloat: Int] = [:]
        for line in pages.joined() { sizes[(line.size * 2).rounded() / 2, default: 0] += line.text.count }
        let headings = HeadingSizes(sizes: sizes, candidates: pages.joined().filter { $0.text.count <= 120 }.map(\.size))

        var blocks: [MDBlock] = []
        var paragraph: [Line] = []
        var listItems: [FlatListItem] = []
        var listLeft: CGFloat?

        func flushParagraph() {
            defer { paragraph = [] }
            guard let first = paragraph.first else { return }
            let text = joinLines(paragraph.map(\.text))
            if options.detectHeadings, text.count <= 160, let level = headings.level(first.size) {
                flushList()
                blocks.append(.heading(level, [.text(text)]))
            } else if paragraph.allSatisfy(\.mono) {
                flushList()
                blocks.append(.code(language: nil, text: paragraph.map(\.text).joined(separator: "\n")))
            } else if let item = listItem(text) {
                let left = first.left
                if listLeft == nil { listLeft = left }
                let level = left > (listLeft ?? left) + 8 ? 2 : 1
                listItems.append(FlatListItem(level: level, ordered: item.ordered, start: item.start, content: [.text(item.text)]))
            } else if !listItems.isEmpty, let last = listItems.last, first.left > (listLeft ?? 0) + 4 {
                // Indented text right after a list item carries on that item.
                listItems[listItems.count - 1].content = [.text(last.content.plainText + " " + text)]
            } else {
                flushList()
                if options.detectHeadings, paragraph.allSatisfy(\.bold), text.count <= 100, !text.hasSuffix(".") {
                    blocks.append(.heading(headings.boldLevel, [.text(text)]))
                } else {
                    blocks.append(.paragraph([.text(text)]))
                }
            }
        }
        func flushList() {
            blocks.append(contentsOf: FlatListItem.lists(listItems))
            listItems = []
            listLeft = nil
        }

        for (n, page) in pages.enumerated() {
            if n > 0 {
                let carriesOn = options.pageBreaks == .none && paragraph.last.map { !endsSentence($0.text) } == true
                    && page.first.map { $0.text.first?.isLowercase == true } == true
                if !carriesOn {
                    flushParagraph()
                    if options.pageBreaks != .none { flushList(); blocks.append(.pageBreak(n + 1)) }
                }
            }
            let gaps = zip(page, page.dropFirst()).map { $0.bottom - $1.top }.filter { $0 > -2 }.sorted()
            // The gap between lines of one paragraph: the small end, as short paragraphs can outnumber long ones.
            let usualGap = gaps.isEmpty ? 2 : gaps[gaps.count / 4]
            for (i, line) in page.enumerated() {
                if let previous = i > 0 ? page[i - 1] : nil {
                    let gap = previous.bottom - line.top
                    let newParagraph = gap > max(usualGap * 1.6 + 1, (previous.top - previous.bottom) * 0.5)
                        || abs(previous.size - line.size) > 1
                        || previous.mono != line.mono
                        || listItem(line.text) != nil
                        || headings.level(previous.size) != nil && headings.level(line.size) == nil
                    if newParagraph { flushParagraph() }
                }
                paragraph.append(line)
            }
        }
        flushParagraph()
        flushList()
        return MDDocument(title: nil, blocks: blocks)
    }

    func lines(_ page: PDFPage) -> [Line] {
        let bounds = page.bounds(for: .mediaBox)
        guard let selection = page.selection(for: bounds) else { return [] }
        var out: [Line] = []
        for line in selection.selectionsByLine() {
            let text = (line.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let rect = line.bounds(for: page)
            var size: CGFloat = 0, boldCount = 0, monoCount = 0, total = 0
            if let attributed = line.attributedString {
                attributed.enumerateAttribute(.font, in: NSRange(location: 0, length: attributed.length)) { value, r, _ in
                    guard let font = value as? NSFont else { return }
                    let count = r.length
                    total += count
                    size = max(size, font.pointSize)
                    let name = font.fontName.lowercased()
                    if font.fontDescriptor.symbolicTraits.contains(.bold) || name.contains("bold") || name.contains("black")
                        || name.contains("heavy") || name.contains("semibold") { boldCount += count }
                    if font.isFixedPitch || ["mono", "courier", "menlo", "consolas"].contains(where: name.contains) { monoCount += count }
                }
            }
            if size == 0 { size = rect.height * 0.8 }
            out.append(Line(text: text, size: (size * 2).rounded() / 2, bold: total > 0 && boldCount * 10 >= total * 9,
                            mono: total > 0 && monoCount * 10 >= total * 9, top: rect.maxY, bottom: rect.minY, left: rect.minX))
        }
        return out
    }

    /// Page numbers, and lines repeated at the top or foot of most pages, aren't the text.
    func withoutRunningHeads(_ pages: [[Line]]) -> [[Line]] {
        func key(_ s: String) -> String { s.replacingOccurrences(of: #"\d+"#, with: "#", options: .regularExpression).lowercased() }
        func isPageNumber(_ s: String) -> Bool {
            s.range(of: #"^(page\s*)?\d{1,4}(\s*(of|/)\s*\d{1,4})?$|^[ivxlc]{1,6}$|^[-–—]\s*\d{1,4}\s*[-–—]$"#,
                    options: [.regularExpression, .caseInsensitive]) != nil
        }
        var counts: [String: Int] = [:]
        if pages.count >= 3 {
            for page in pages {
                for line in Set((page.prefix(2) + page.suffix(2)).map { key($0.text) }) { counts[line, default: 0] += 1 }
            }
        }
        let threshold = max(3, pages.count / 2)
        return pages.map { page in
            page.enumerated().filter { i, line in
                let edge = i < 2 || i >= page.count - 2
                guard edge else { return true }
                if isPageNumber(line.text) { return false }
                return (counts[key(line.text)] ?? 0) < threshold
            }.map(\.element)
        }
    }

    func listItem(_ text: String) -> (ordered: Bool, start: Int, text: String)? {
        if let first = text.first, "•◦▪▫‣⁃●○■□–-*".contains(first), text.count > 2, text.dropFirst().first == " " {
            return (false, 1, String(text.dropFirst(2)))
        }
        if let range = text.range(of: #"^\d{1,3}[.)]\s+"#, options: .regularExpression) {
            let number = Int(text[range].filter(\.isNumber)) ?? 1
            return (true, number, String(text[range.upperBound...]))
        }
        return nil
    }

    func endsSentence(_ s: String) -> Bool {
        guard let last = s.last else { return true }
        return ".!?:;\"”)".contains(last)
    }

    /// Lines into one paragraph: words broken with a hyphen at a line's end are joined again.
    func joinLines(_ lines: [String]) -> String {
        var out = ""
        for line in lines {
            if out.isEmpty { out = line; continue }
            if out.hasSuffix("-"), out.dropLast().last?.isLetter == true, line.first?.isLowercase == true {
                out.removeLast()
                out += line
            } else {
                out += " " + line
            }
        }
        return out
    }
}
