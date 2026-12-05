import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// JSON on the left, Dart in the middle, options on the right. The Dart is made again on every change.
struct JSONToDartView: View {
    @Bindable var toolbox: ToolboxController
    @Environment(\.settingsTheme) private var t

    var body: some View {
        VStack(spacing: 0) {
            ToolHeader(title: "JSON to Dart", subtitle: "Paste JSON from an API and get model classes for your Flutter app.") {
                SettingsButton(title: "Open JSON…", systemImage: "folder") { openFile() }
                SettingsButton(title: "Paste", systemImage: "doc.on.clipboard") {
                    if let text = NSPasteboard.general.string(forType: .string) { toolbox.dartInput = text }
                }
            }
            HStack(spacing: 12) {
                ToolPane(title: "JSON", accessory: {
                    ToolIconButton(symbol: "text.alignleft", help: "Format the JSON") { format() }
                        .disabled(!isValidJSON)
                    ToolIconButton(symbol: "arrow.down.right.and.arrow.up.left", help: "Put the JSON on one line") { minify() }
                        .disabled(!isValidJSON)
                    ToolIconButton(symbol: "xmark.circle", help: "Clear") { toolbox.dartInput = "" }
                        .disabled(toolbox.dartInput.isEmpty)
                }, content: {
                    CodeTextView(text: $toolbox.dartInput, language: .json,
                                 placeholder: "Paste or type JSON here, such as an API's answer. Comments and trailing commas are fine.")
                }, footer: { inputStatus })
                .frame(minWidth: 250)

                ToolPane(title: output.map { "Dart · " + $0.fileName } ?? "Dart", accessory: {
                    ToolIconButton(symbol: "doc.on.doc", help: "Copy the Dart") { if let code = output?.code { ToolboxFiles.copy(code) } }
                        .disabled(output == nil)
                    ToolIconButton(symbol: "square.and.arrow.down", help: "Save the Dart file…") {
                        if let output { ToolboxFiles.save(output.code, name: output.fileName, in: toolbox.toolboxWindow) }
                    }
                    .disabled(output == nil)
                }, content: {
                    CodeTextView(text: .constant(output?.code ?? ""), language: .dart, editable: false,
                                 placeholder: "The Dart classes appear here.")
                }, footer: { outputStatus })
                .frame(minWidth: 300)

                options.frame(width: 248)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
    }

    private var output: DartGenerator.Output? {
        if case .success(let output) = toolbox.dartResult { return output }
        return nil
    }

    private var isValidJSON: Bool { (try? OrderedJSON.parse(toolbox.dartInput)) != nil }

    @ViewBuilder private var inputStatus: some View {
        if case .failure(let failure) = toolbox.dartResult {
            ToolStatus(text: failure.description, tone: .error, symbol: "exclamationmark.triangle.fill")
        } else if toolbox.dartResult != nil {
            ToolStatus(text: "Valid JSON", tone: .good, symbol: "checkmark.circle.fill")
        }
    }

    @ViewBuilder private var outputStatus: some View {
        if let output {
            let count = output.classNames.count
            ToolStatus(text: count == 1 ? "1 class: \(output.classNames[0])" : "\(count) classes: " + output.classNames.joined(separator: ", "))
        }
    }

    private var needsBuildRunner: Bool { toolbox.dartOptions.style != .plain }

    @ViewBuilder private var options: some View {
        let style = toolbox.dartOptions.style
        OptionsColumn {
            OptionSection(title: "Classes") {
                OptionTextField(title: "Top class name", placeholder: "Model", text: $toolbox.dartOptions.rootName)
                OptionTextField(title: "Name ending", placeholder: "e.g. Dto or Model", text: $toolbox.dartOptions.suffix)
                OptionPicker(title: "Style", options: DartOptions.Style.allCases.map { ($0, $0.title) }, selection: $toolbox.dartOptions.style)
                if needsBuildRunner {
                    Text("Run `dart run build_runner build` to make the \(style == .freezed ? ".freezed.dart and " : "").g.dart file.")
                        .font(.system(size: 10.5)).foregroundStyle(t.p.tertiary).fixedSize(horizontal: false, vertical: true)
                }
            }
            OptionSection(title: "Fields") {
                OptionPicker(title: "Nullable fields", options: DartOptions.Nullability.allCases.map { ($0, $0.title) },
                             selection: $toolbox.dartOptions.nullability)
                OptionToggle(title: "camelCase names", help: "user_name becomes userName, read from \"user_name\"",
                             isOn: $toolbox.dartOptions.camelCase)
                OptionToggle(title: "Final fields", isOn: $toolbox.dartOptions.finalFields).disabled(style == .freezed)
                OptionToggle(title: "Dates as DateTime", help: "Strings that look like dates", isOn: $toolbox.dartOptions.dates)
                OptionToggle(title: "num for numbers", help: "Instead of int and double", isOn: $toolbox.dartOptions.useNum)
                OptionToggle(title: "Default values", help: "Empty strings, 0, false and [] instead of null",
                             isOn: $toolbox.dartOptions.defaults)
                OptionToggle(title: "Sort fields by name", isOn: $toolbox.dartOptions.sortFields)
            }
            OptionSection(title: "Methods") {
                OptionToggle(title: "const constructor", isOn: $toolbox.dartOptions.constConstructor).disabled(style == .freezed)
                OptionToggle(title: "fromJson", isOn: $toolbox.dartOptions.fromJson)
                OptionToggle(title: "toJson", isOn: $toolbox.dartOptions.toJson)
                OptionToggle(title: "copyWith", isOn: $toolbox.dartOptions.copyWith).disabled(style == .freezed)
                OptionToggle(title: "toString", isOn: $toolbox.dartOptions.toStringMethod).disabled(style == .freezed)
                OptionPicker(title: "Equality", options: DartOptions.Equality.allCases.map { ($0, $0.title) },
                             selection: $toolbox.dartOptions.equality)
                    .disabled(style == .freezed)
                if style == .freezed {
                    Text("Freezed writes copyWith, toString and equality itself.")
                        .font(.system(size: 10.5)).foregroundStyle(t.p.tertiary).fixedSize(horizontal: false, vertical: true)
                }
            }
            SettingsButton(title: "Reset Options", systemImage: "arrow.counterclockwise") {
                toolbox.dartOptions = DartOptions()
            }
        }
    }

    private func format() {
        if let json = try? OrderedJSON.parse(toolbox.dartInput) { toolbox.dartInput = json.text(indent: 2) }
    }

    private func minify() {
        if let json = try? OrderedJSON.parse(toolbox.dartInput) { toolbox.dartInput = json.text(indent: 0) }
    }

    private func openFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json, .plainText] + ["arb", "geojson"].compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = false
        let read = { (response: NSApplication.ModalResponse) in
            guard response == .OK, let url = panel.url, let text = try? FileToMarkdown.readText(url) else { return }
            toolbox.dartInput = text
            let name = url.deletingPathExtension().lastPathComponent
            if !name.isEmpty { toolbox.dartOptions.rootName = DartGenerator.pascalCase(name) }
        }
        if let window = toolbox.toolboxWindow { panel.beginSheetModal(for: window, completionHandler: read) } else { read(panel.runModal()) }
    }
}
