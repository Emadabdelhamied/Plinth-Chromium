import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// A file, a page, a link or the clipboard in; Markdown out, with the options on the right.
struct FileToMarkdownView: View {
    @Bindable var toolbox: ToolboxController
    @State private var link = ""
    @State private var dropping = false
    @Environment(\.settingsTheme) private var t

    var body: some View {
        VStack(spacing: 0) {
            ToolHeader(title: "File to Markdown", subtitle: "Word, PDF, RTF, web pages, CSV, JSON, notebooks, code and text.") {
                SettingsButton(title: "Open File…", systemImage: "folder", style: .accent) { openFile() }
                SettingsButton(title: "This Page", systemImage: "safari") { toolbox.convertFrontPage() }
                    .help("The page in front of your Lintel window")
                SettingsButton(title: "Paste", systemImage: "doc.on.clipboard") { toolbox.convertPasteboard() }
                    .help("HTML, rich text or plain text from the clipboard")
            }
            HStack(spacing: 12) {
                VStack(spacing: 10) {
                    linkField
                    ToolPane(title: title, accessory: {
                        if toolbox.markdownBusy { ProgressView().controlSize(.small) }
                        ToolIconButton(symbol: "doc.on.doc", help: "Copy the Markdown") { ToolboxFiles.copy(toolbox.markdownText) }
                            .disabled(toolbox.markdownText.isEmpty)
                        ToolIconButton(symbol: "square.and.arrow.down", help: "Save the Markdown…") { save() }
                            .disabled(toolbox.markdownText.isEmpty)
                        ToolIconButton(symbol: "xmark.circle", help: "Clear") { toolbox.clearMarkdown() }
                            .disabled(toolbox.markdownConversion == nil && toolbox.markdownError == nil)
                    }, content: {
                        if toolbox.markdownText.isEmpty && !toolbox.markdownBusy {
                            dropZone
                        } else {
                            CodeTextView(text: .constant(toolbox.markdownText), language: .markdown, editable: false, wraps: true)
                        }
                    }, footer: { status })
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(t.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4])).opacity(dropping ? 1 : 0))
                    .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in drop(providers) }
                }
                .frame(minWidth: 380)
                options.frame(width: 262)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
    }

    private var title: String {
        guard let c = toolbox.markdownConversion else { return "Markdown" }
        return "Markdown · " + c.name + ".md"
    }

    private var linkField: some View {
        HStack(spacing: 8) {
            Image(systemName: "link").font(.system(size: 11, weight: .semibold)).foregroundStyle(t.p.tertiary)
            TextField("Or a web address: a page, a PDF, a Word file…", text: $link)
                .textFieldStyle(.plain).font(.system(size: 12.5)).autocorrectionDisabled()
                .onSubmit { convertLink() }
            SettingsButton(title: "Convert") { convertLink() }
                .disabled(link.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(.leading, 12).padding(.trailing, 4).frame(height: 36)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(t.p.inputFill))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(t.p.border, lineWidth: 0.5))
    }

    private var dropZone: some View {
        VStack(spacing: 10) {
            Image(systemName: "arrow.down.doc").font(.system(size: 30, weight: .light)).foregroundStyle(t.accentText)
            Text("Drop a file here").font(Brand.display(16)).foregroundStyle(t.p.primary)
            Text("Word (.docx, .doc), PDF, RTF, OpenDocument, HTML, web archives, CSV and TSV, JSON, Jupyter notebooks, "
                 + "pictures, source code and plain text.")
                .font(.system(size: 11.5)).foregroundStyle(t.p.secondary).multilineTextAlignment(.center)
                .frame(maxWidth: 380)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { openFile() }
    }

    @ViewBuilder private var status: some View {
        if let error = toolbox.markdownError {
            ToolStatus(text: error, tone: .error, symbol: "exclamationmark.triangle.fill")
        } else if let c = toolbox.markdownConversion {
            let pictures = c.document.images.count
            let words = toolbox.markdownText.split(whereSeparator: { $0.isWhitespace }).count
            let parts = [c.kind, c.source, "\(words) words", pictures > 0 ? (pictures == 1 ? "1 picture" : "\(pictures) pictures") : nil]
            ToolStatus(text: parts.compactMap { $0 }.joined(separator: " · ")
                       + (pictures > 0 && toolbox.markdownOptions.images == .files ? ". Pictures are saved in a folder beside the file." : ""))
        }
    }

    @ViewBuilder private var options: some View {
        OptionsColumn {
            OptionSection(title: "Reading") {
                OptionToggle(title: "Find headings", help: "Word, RTF, PDF: bigger or bold lines become headings",
                             isOn: $toolbox.markdownOptions.detectHeadings)
                OptionToggle(title: "Main content only", help: "Web pages: leave out menus, sidebars and footers",
                             isOn: $toolbox.markdownOptions.mainContentOnly)
                OptionPicker(title: "Pictures", options: [(.files, "Files in a folder beside it"), (.dataURI, "Inside the Markdown"),
                                                          (.altText, "Their description only"), (.drop, "Leave out")],
                             selection: $toolbox.markdownOptions.images)
                OptionPicker(title: "Page breaks (PDF, Word)", options: [(.none, "Leave out"), (.rule, "Horizontal rule"),
                                                                         (.comment, "Comment with page number")],
                             selection: $toolbox.markdownOptions.pageBreaks)
            }
            OptionSection(title: "CSV and JSON") {
                OptionToggle(title: "First row is a header", isOn: $toolbox.markdownOptions.csvHeader)
                OptionPicker(title: "CSV separator", options: [(.auto, "Find it"), (.comma, "Comma"), (.semicolon, "Semicolon"),
                                                               (.tab, "Tab"), (.pipe, "Pipe")],
                             selection: $toolbox.markdownOptions.csvDelimiter)
                OptionToggle(title: "Numbers aligned right", isOn: $toolbox.markdownOptions.alignNumbers)
                OptionPicker(title: "JSON as", options: [(.codeBlock, "Code block"), (.table, "Table"), (.outline, "Outline list")],
                             selection: $toolbox.markdownOptions.jsonStyle)
                OptionPicker(title: "Plain text as", options: [(.paragraphs, "Paragraphs"), (.codeBlock, "Code block")],
                             selection: $toolbox.markdownOptions.textStyle)
            }
            OptionSection(title: "Writing") {
                OptionPicker(title: "Headings", options: [(.atx, "# Heading"), (.setext, "Underlined")],
                             selection: $toolbox.markdownOptions.headingStyle)
                OptionPicker(title: "Top heading", options: [(1, "# (level 1)"), (2, "## (level 2)"), (3, "### (level 3)")],
                             selection: $toolbox.markdownOptions.topHeadingLevel)
                OptionPicker(title: "Bullets", options: MarkdownOptions.Bullet.allCases.map { ($0, $0.rawValue + " item") },
                             selection: $toolbox.markdownOptions.bullet)
                OptionPicker(title: "Emphasis", options: [(.star, "*italic* **bold**"), (.underscore, "_italic_ __bold__")],
                             selection: $toolbox.markdownOptions.emphasis)
                OptionPicker(title: "Code blocks", options: [(.backticks, "``` fences"), (.tildes, "~~~ fences"), (.indented, "Indented")],
                             selection: $toolbox.markdownOptions.codeBlocks)
                OptionPicker(title: "Links", options: [(.inline, "[text](url)"), (.reference, "[text][1] with a list"), (.textOnly, "Text only")],
                             selection: $toolbox.markdownOptions.links)
                OptionPicker(title: "Tables", options: [(.gfm, "Markdown tables"), (.html, "HTML tables"), (.text, "Plain text")],
                             selection: $toolbox.markdownOptions.tables)
                OptionPicker(title: "Line breaks", options: [(.backslash, "Backslash"), (.spaces, "Two spaces"), (.html, "<br>")],
                             selection: $toolbox.markdownOptions.lineBreaks)
                OptionPicker(title: "Wrap lines", options: [(0, "Don't wrap"), (72, "At 72 characters"), (80, "At 80 characters"),
                                                            (100, "At 100 characters"), (120, "At 120 characters")],
                             selection: $toolbox.markdownOptions.wrap)
                OptionToggle(title: "Escape Markdown characters", help: "So * and # in the text stay as they are",
                             isOn: $toolbox.markdownOptions.escapeText)
                OptionToggle(title: "Front matter", help: "Title, source and date in YAML at the top", isOn: $toolbox.markdownOptions.frontMatter)
                OptionToggle(title: "Table of contents", isOn: $toolbox.markdownOptions.tableOfContents)
            }
            SettingsButton(title: "Reset Options", systemImage: "arrow.counterclockwise") { toolbox.markdownOptions = MarkdownOptions() }
        }
    }

    private func convertLink() {
        let text = link.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        toolbox.convertLink(text)
    }

    private func openFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = FileToMarkdown.readableTypes
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.treatsFilePackagesAsDirectories = false
        let read = { (response: NSApplication.ModalResponse) in
            guard response == .OK, let url = panel.url else { return }
            toolbox.convertMarkdown(.file(url))
        }
        if let window = toolbox.toolboxWindow { panel.beginSheetModal(for: window, completionHandler: read) } else { read(panel.runModal()) }
    }

    private func drop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else { return false }
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            guard let url else { return }
            Task { @MainActor in toolbox.convertMarkdown(.file(url)) }
        }
        return true
    }

    private func save() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = (toolbox.markdownConversion?.name ?? "Document") + ".md"
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.canCreateDirectories = true
        let write = { (response: NSApplication.ModalResponse) in
            guard response == .OK, let url = panel.url else { return }
            do { try toolbox.saveMarkdown(to: url) } catch {
                NSAlert(error: error).runModal()
            }
        }
        if let window = toolbox.toolboxWindow { panel.beginSheetModal(for: window, completionHandler: write) } else { write(panel.runModal()) }
    }
}
