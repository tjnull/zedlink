import SwiftUI

enum TerminalPalette: String, CaseIterable {
    case oled = "OLED", nord = "Nord", dusk = "Violet dusk", custom = "Custom"

    var background: Color {
        switch self {
        case .oled: .black
        case .nord: Color(red: 0.18, green: 0.20, blue: 0.25)
        case .dusk: Color(red: 0.16, green: 0.16, blue: 0.22)
        case .custom: terminalColor(TerminalPalette.customBackground) ?? .black
        }
    }
    var ink: Color {
        switch self {
        case .oled: .white
        case .nord: Color(red: 0.90, green: 0.94, blue: 0.98)
        case .dusk: Color(red: 0.97, green: 0.92, blue: 1)
        case .custom: terminalColor(TerminalPalette.customInk) ?? .white
        }
    }
    var accent: Color {
        switch self {
        case .oled: .mint
        case .nord: Color(red: 0.53, green: 0.75, blue: 0.82)
        case .dusk: Color(red: 0.78, green: 0.66, blue: 1)
        case .custom: ink
        }
    }

    static var customBackground: String { UserDefaults.standard.string(forKey: "zedlink.terminalBackground") ?? "#071520" }
    static var customInk: String { UserDefaults.standard.string(forKey: "zedlink.terminalInk") ?? "#DAFFF2" }
}

struct TerminalPreferences: View {
    @AppStorage("zedlink.terminalPalette") private var palette = TerminalPalette.oled
    @AppStorage("zedlink.terminalBackground") private var background = "#071520"
    @AppStorage("zedlink.terminalInk") private var ink = "#DAFFF2"
    @AppStorage("zedlink.terminalSwipe") private var swipe = true
    @AppStorage("zedlink.terminalDoubleTap") private var tap = "focus"
    @AppStorage("zedlink.terminalQuickKey") private var shortcut = "Ctrl C"
    let size: Int

    var body: some View {
        Text("$ git status --short\n M Sources/App.swift")
            .font(.system(size: CGFloat(size), design: .monospaced))
            .foregroundStyle(palette.ink).padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.background, in: RoundedRectangle(cornerRadius: 8))
            .accessibilityLabel("Terminal size preview")
        Picker("Theme", selection: $palette) {
            ForEach(TerminalPalette.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        if palette == .custom {
            colorPicker("Background", value: $background)
            colorPicker("Text", value: $ink)
            Button("Reset custom colors") { ink = "#DAFFF2"; background = "#071520" }
        }
        Toggle("Swipe output to switch terminals", isOn: $swipe)
        Picker("Double tap output", selection: $tap) {
            Text("Toggle controls").tag("focus")
            Text("Jump to latest").tag("latest")
            Text("Off").tag("off")
        }
        Picker("Directional pad shortcut", selection: $shortcut) {
            ForEach(TerminalPad.shortcuts, id: \.self) { Text($0).tag($0) }
        }
    }

    private func colorPicker(_ title: String, value: Binding<String>) -> some View {
        ColorPicker(title, selection: Binding(get: { terminalColor(value.wrappedValue) ?? .black }, set: { color in
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
            if UIColor(color).getRed(&r, green: &g, blue: &b, alpha: nil) {
                let components = [r, g, b].map { Int((min(1, max(0, $0)) * 255).rounded()) }
                value.wrappedValue = String(format: "#%02X%02X%02X", components[0], components[1], components[2])
            }
        }), supportsOpacity: false)
    }
}

struct TerminalPad: View {
    static let shortcuts = ["Ctrl C", "Ctrl D", "Ctrl L", "Ctrl R", "Ctrl Z", "Home", "End"]
    static let codes = ["Ctrl C": "\u{03}", "Ctrl D": "\u{04}", "Ctrl L": "\u{0c}", "Ctrl R": "\u{12}",
                        "Ctrl Z": "\u{1a}", "Home": "\u{1b}[H", "End": "\u{1b}[F"]
    static let functions = ["OP", "OQ", "OR", "OS", "[15~", "[17~", "[18~", "[19~", "[20~", "[21~", "[23~", "[24~"]
    @AppStorage("zedlink.terminalQuickKey") private var shortcut = "Ctrl C"
    let send: (String, String) -> Void

    var body: some View {
        Grid(horizontalSpacing: 4, verticalSpacing: 4) {
            GridRow {
                key("Esc", "\u{1b}")
                key("↑", "\u{1b}[A", "Up")
                key("Tab", "\t")
            }
            GridRow {
                key("←", "\u{1b}[D", "Left")
                key("↓", "\u{1b}[B", "Down")
                key("→", "\u{1b}[C", "Right")
            }
            GridRow {
                if let code = Self.codes[shortcut] { key(shortcut, code) }
                else { key("Home", "\u{1b}[H") }
                key("⌫", "\u{7f}", "Backspace")
                Menu("Fn") {
                    ForEach(Self.functions.indices, id: \.self) { i in
                        Button("F\(i + 1)") { send("F\(i + 1)", "\u{1b}" + Self.functions[i]) }
                    }
                    ForEach(Self.shortcuts, id: \.self) { name in
                        Button(name) { if let code = Self.codes[name] { send(name, code) } }
                    }
                }.frame(minWidth: 52, minHeight: 44)
            }
        }
        .buttonStyle(.borderless).font(.callout.monospaced().bold())
        .padding(6).background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 15))
        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
    }

    private func key(_ title: String, _ code: String, _ label: String? = nil) -> some View {
        Button { send(title, code) } label: {
            Text(title).font(.callout.monospaced()).frame(minWidth: 52, minHeight: 44)
                .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 9))
        }.accessibilityLabel(label ?? title)
    }
}

struct CommandSnippet: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var command: String
    var valid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 60 &&
            !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !TerminalSubmission.requiresReview(command) && command.utf8.count < TerminalSubmission.limit
    }

    static func storageKey(_ scope: [String]) -> String? {
        guard scope.count == 5, !scope[0].isEmpty, !scope[1].isEmpty else { return nil }
        return "zedlink.commands." + scope[0] + "." + scope[1]
    }
}

struct CommandSnippets: View {
    @Environment(\.dismiss) private var dismiss
    let scope: [String]
    @Binding var draft: String
    @State private var entries: [CommandSnippet] = []
    @State private var item = CommandSnippet(name: "", command: "")
    @State private var storageIssue = ""
    @State private var loaded = false

    var body: some View {
        NavigationStack {
            List {
                if !storageIssue.isEmpty { Text(storageIssue).foregroundStyle(.orange) }
                Section {
                    TextField("Name", text: $item.name)
                    TextField("One-line command", text: $item.command, axis: .vertical)
                        .font(.body.monospaced()).autocorrectionDisabled().textInputAutocapitalization(.never)
                    Button("Save snippet") {
                        if save([item] + entries) { item = CommandSnippet(name: "", command: "") }
                    }.disabled(!loaded || !item.valid || entries.count >= 50)
                } header: { Text("New command") }
                footer: { Text("Saved on this device for this workspace. Keep passwords and tokens out of snippets.") }
                Section("Insert into draft") {
                    ForEach(entries) { entry in
                        Button {
                            draft += (draft.isEmpty ? "" : " ") + entry.command
                            dismiss()
                        } label: {
                            VStack(alignment: .leading) {
                                Text(entry.name).font(.headline)
                                Text(entry.command).font(.caption.monospaced()).foregroundStyle(.secondary)
                            }
                        }
                    }.onDelete { offsets in
                        var remaining = entries
                        remaining.remove(atOffsets: offsets)
                        _ = save(remaining)
                    }
                }
            }
            .navigationTitle("Workspace snippets").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .primaryAction) { EditButton() }
            }
            .onAppear {
                guard !loaded, let key = CommandSnippet.storageKey(scope) else { return }
                do {
                    let text = try LocalVault.shared.draft(key)
                    if !text.isEmpty { entries = try JSONDecoder().decode([CommandSnippet].self, from: Data(text.utf8)) }
                    item.command = draft
                    loaded = true
                } catch { storageIssue = "Unlock this device to read your snippets." }
            }
        }
    }

    private func save(_ updated: [CommandSnippet]) -> Bool {
        guard loaded, let key = CommandSnippet.storageKey(scope) else { return false }
        do {
            let text = String(decoding: try JSONEncoder().encode(updated), as: UTF8.self)
            try LocalVault.shared.saveDraft(updated.isEmpty ? "" : text, name: key)
            entries = updated
            storageIssue = ""
            return true
        } catch { storageIssue = "Couldn’t save changes. Unlock your device and try again."; return false }
    }
}
