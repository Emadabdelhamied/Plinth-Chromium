import SwiftUI
import AppKit
import PlinthPanels

/// The Toolbox window: its tools on the left, the chosen one on the right. Styled like Settings.
struct ToolboxRoot: View {
    let app: ChromiumApp
    var toolbox: ToolboxController
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let theme = SettingsTheme(p: PanelPalette(scheme), accent: app.accent(scheme),
                                  amber: scheme == .dark ? Color(red: 0.95, green: 0.70, blue: 0.30) : Color(red: 0.70, green: 0.42, blue: 0.0),
                                  danger: scheme == .dark ? Color(red: 1.0, green: 0.45, blue: 0.45) : Color(red: 0.78, green: 0.18, blue: 0.18),
                                  isDark: scheme == .dark)
        HStack(spacing: 0) {
            ToolboxSidebar(toolbox: toolbox)
                .frame(width: 214)
            Rectangle().fill(theme.p.divider).frame(width: 0.5)
            Group {
                switch toolbox.selected {
                case .jsonToDart: JSONToDartView(toolbox: toolbox)
                case .markdown: FileToMarkdownView(toolbox: toolbox)
                case .request: RequestView(toolbox: toolbox)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(scheme == .dark ? theme.p.surface.opacity(0.8) : Color.clear)
        .environment(\.settingsTheme, theme)
        .tint(theme.accent)
        .ignoresSafeArea()
    }
}

private struct ToolboxSidebar: View {
    var toolbox: ToolboxController
    @Environment(\.settingsTheme) private var t

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                LintelMarkView(size: 22)
                Text("Lintel").font(Brand.display(17))
            }
            .padding(.leading, 10).padding(.bottom, 10)
            Text("Toolbox").font(Brand.display(11, weight: .bold)).tracking(0.8).textCase(.uppercase)
                .foregroundStyle(t.p.tertiary).padding(.leading, 12).padding(.bottom, 6)
                .accessibilityAddTraits(.isHeader)
            ForEach(ToolboxTool.allCases) { tool in
                ToolboxSidebarItem(tool: tool, selected: toolbox.selected == tool) { toolbox.selected = tool }
            }
            Spacer()
            VStack(alignment: .leading, spacing: 4) {
                Label("Device frame", systemImage: "iphone").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(t.p.secondary)
                Text("Show a page as a phone or tablet: View ▸ Show as Device (⇧⌘M), or the phone button in the Flutter bar.")
                    .font(.system(size: 11)).foregroundStyle(t.p.tertiary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(t.p.fill.opacity(0.6)))
        }
        .padding(.horizontal, 10)
        .padding(.top, 46)
        .padding(.bottom, 12)
    }
}

private struct ToolboxSidebarItem: View {
    var tool: ToolboxTool
    var selected: Bool
    var action: () -> Void
    @Environment(\.settingsTheme) private var t
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: tool.symbol).font(.system(size: 12.5, weight: .medium))
                    .frame(width: 18).foregroundStyle(selected ? t.p.onAccent : t.accentText)
                VStack(alignment: .leading, spacing: 1) {
                    Text(tool.title).font(.system(size: 13, weight: selected ? .semibold : .medium)).lineLimit(1)
                        .foregroundStyle(selected ? t.p.onAccent : t.p.primary)
                    Text(tool.subtitle).font(.system(size: 10.5)).lineLimit(1)
                        .foregroundStyle(selected ? t.p.onAccent.opacity(0.8) : t.p.tertiary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).frame(height: 42)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(selected ? t.accent : (hovered ? t.p.hover : .clear)))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

// MARK: - Shared pieces

/// A tool's title row: name and a line about it, then its actions.
struct ToolHeader<Actions: View>: View {
    var title: String
    var subtitle: String
    @ViewBuilder var actions: Actions
    @Environment(\.settingsTheme) private var t

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Brand.display(21)).foregroundStyle(t.p.primary).accessibilityAddTraits(.isHeader)
                Text(subtitle).font(.system(size: 12)).foregroundStyle(t.p.secondary).lineLimit(1)
            }
            Spacer(minLength: 12)
            actions
        }
        .padding(.horizontal, 20)
        .padding(.top, 30)
        .padding(.bottom, 12)
    }
}

/// A rounded box holding a code view, with a title strip above and an optional strip below.
struct ToolPane<Content: View, Accessory: View, Footer: View>: View {
    var title: String
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content
    @ViewBuilder var footer: Footer
    @Environment(\.settingsTheme) private var t

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(title.uppercased()).font(Brand.display(10.5, weight: .bold)).tracking(0.7).foregroundStyle(t.p.tertiary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                accessory
            }
            .padding(.horizontal, 12).frame(height: 34)
            Rectangle().fill(t.p.divider).frame(height: 0.5)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            footer
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(t.p.surface.opacity(t.isDark ? 0.55 : 0.85)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(t.p.border, lineWidth: 0.5))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

extension ToolPane where Footer == EmptyView {
    init(title: String, @ViewBuilder accessory: () -> Accessory, @ViewBuilder content: () -> Content) {
        self.init(title: title, accessory: accessory, content: content, footer: { EmptyView() })
    }
}

/// A one-line message under a pane: what went wrong, or what came out.
struct ToolStatus: View {
    enum Tone { case plain, good, error }
    var text: String
    var tone: Tone = .plain
    var symbol: String? = nil
    @Environment(\.settingsTheme) private var t

    var body: some View {
        let colour: Color = switch tone {
        case .plain: t.p.secondary
        case .good: t.accentText
        case .error: t.danger
        }
        HStack(spacing: 6) {
            if let symbol { Image(systemName: symbol).font(.system(size: 10.5, weight: .semibold)) }
            Text(text).font(.system(size: 11.5)).lineLimit(2).textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .foregroundStyle(colour)
        .padding(.horizontal, 12).padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(t.p.fill.opacity(0.45))
    }
}

/// A small icon button for pane strips.
struct ToolIconButton: View {
    var symbol: String
    var help: String
    var action: () -> Void
    @Environment(\.settingsTheme) private var t
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(hovered ? t.p.primary : t.p.secondary)
                .frame(width: 26, height: 24)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovered ? t.p.hover : .clear))
                .contentShape(Rectangle())
                .opacity(isEnabled ? 1 : 0.4)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// The options column beside a tool.
struct OptionsColumn<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.settingsTheme) private var t

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) { content }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.automatic)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(t.p.surface.opacity(t.isDark ? 0.55 : 0.85)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(t.p.border, lineWidth: 0.5))
    }
}

struct OptionSection<Content: View>: View {
    var title: String
    @ViewBuilder var content: Content
    @Environment(\.settingsTheme) private var t

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased()).font(Brand.display(10.5, weight: .bold)).tracking(0.7).foregroundStyle(t.p.tertiary)
                .accessibilityAddTraits(.isHeader)
            content
        }
    }
}

struct OptionToggle: View {
    var title: String
    var help: String? = nil
    @Binding var isOn: Bool
    @Environment(\.settingsTheme) private var t
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12.5)).foregroundStyle(t.p.primary)
                if let help { Text(help).font(.system(size: 10.5)).foregroundStyle(t.p.tertiary).fixedSize(horizontal: false, vertical: true) }
            }
        }
        .toggleStyle(.checkbox)
        .opacity(isEnabled ? 1 : 0.45)
    }
}

/// A labelled menu of choices, filling the column.
struct OptionPicker<Value: Hashable>: View {
    var title: String
    var options: [(Value, String)]
    @Binding var selection: Value
    @Environment(\.settingsTheme) private var t
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 11.5, weight: .medium)).foregroundStyle(t.p.secondary)
            Menu {
                ForEach(options.indices, id: \.self) { i in
                    Button { selection = options[i].0 } label: {
                        if options[i].0 == selection { Label(options[i].1, systemImage: "checkmark") } else { Text(options[i].1) }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(options.first { $0.0 == selection }?.1 ?? "").font(.system(size: 12, weight: .medium)).foregroundStyle(t.p.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(t.p.secondary)
                }
                .padding(.horizontal, 10).frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(t.p.fill))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(t.p.border, lineWidth: 0.5))
                .contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .opacity(isEnabled ? 1 : 0.45)
            .accessibilityLabel(title)
        }
    }
}

struct OptionTextField: View {
    var title: String
    var placeholder: String
    @Binding var text: String
    @Environment(\.settingsTheme) private var t

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 11.5, weight: .medium)).foregroundStyle(t.p.secondary)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .autocorrectionDisabled()
                .padding(.horizontal, 10).frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(t.p.inputFill))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(t.p.border, lineWidth: 0.5))
                .accessibilityLabel(title)
        }
    }
}

enum ToolboxFiles {
    @MainActor
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @MainActor
    static func save(_ text: String, name: String, in window: NSWindow?) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.canCreateDirectories = true
        let write = { (response: NSApplication.ModalResponse) in
            guard response == .OK, let url = panel.url else { return }
            try? Data(text.utf8).write(to: url, options: .atomic)
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: write) } else { write(panel.runModal()) }
    }
}
