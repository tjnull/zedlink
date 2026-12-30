import SwiftUI
import UIKit

enum TerminalDisplay {
    static let sizes = [12, 15, 18, 21, 24]

    static func zoom(_ current: Int, scale: CGFloat) -> Int {
        guard scale.isFinite, scale > 0 else { return current }
        let target = CGFloat(current) * scale
        return sizes.min { abs(CGFloat($0) - target) < abs(CGFloat($1) - target) } ?? current
    }
}

enum TerminalSubmission {
    static let limit = 16 * 1024

    static func bytes(_ draft: String, suffix: String) -> Int {
        draft.utf8.count + suffix.utf8.count
    }

    static func requiresReview(_ draft: String) -> Bool {
        draft.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) && $0.value != 9 }
    }

    @MainActor static func configure(_ view: UITextView) {
        view.autocapitalizationType = .none
        view.autocorrectionType = .no
        view.spellCheckingType = .no
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.smartInsertDeleteType = .no
        view.inlinePredictionType = .no
        if #available(iOS 18.0, *) { view.writingToolsBehavior = .none }
        view.keyboardType = .default
        view.keyboardAppearance = .dark
        view.returnKeyType = .default
    }
}

/// A local buffer. Only explicit terminal controls can send input to the desktop.
struct TerminalEditor: UIViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    var pointSize: CGFloat
    var lines: Int

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        TerminalSubmission.configure(view)
        view.accessibilityIdentifier = "terminal-draft"
        view.accessibilityLabel = "Terminal draft"
        view.accessibilityHint = "Return adds a new line. Choose Run to send."
        view.delegate = context.coordinator
        view.backgroundColor = .clear
        view.textColor = .white
        view.tintColor = UIColor(red: 0.41, green: 0.95, blue: 0.8, alpha: 1)
        view.textContainer.lineFragmentPadding = 0
        view.textContainerInset = UIEdgeInsets(top: 10, left: 2, bottom: 10, right: 2)
        view.isScrollEnabled = true
        view.indicatorStyle = .white
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.owner = self
        if view.font?.pointSize != pointSize {
            view.font = .monospacedSystemFont(ofSize: pointSize, weight: .medium)
        }
        if view.markedTextRange == nil, view.text != text {
            view.text = text
            view.selectedRange = NSRange(location: text.utf16.count, length: 0)
            view.scrollRangeToVisible(view.selectedRange)
        }
        if !focused && view.isFirstResponder { view.resignFirstResponder() }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let content = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        let maximum = ceil((uiView.font?.lineHeight ?? 22) * CGFloat(lines)) + 20
        return CGSize(width: width, height: max(46, min(content.height, maximum)))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var owner: TerminalEditor
        init(_ owner: TerminalEditor) { self.owner = owner }
        func textViewDidBeginEditing(_ view: UITextView) { owner.focused = true }
        func textViewDidEndEditing(_ view: UITextView) { owner.focused = false }
        func textViewDidChange(_ view: UITextView) {
            owner.text = view.text
            view.invalidateIntrinsicContentSize()
            // Wrapping and keyboard transitions change the viewport after this edit.
            DispatchQueue.main.async { [weak view] in
                guard let view, view.isFirstResponder, view.markedTextRange == nil else { return }
                view.scrollRangeToVisible(view.selectedRange)
            }
        }
    }
}

struct TerminalComposer: View {
    @EnvironmentObject private var session: SessionManager
    @Environment(\.verticalSizeClass) private var heightClass
    @ScaledMetric(relativeTo: .body) private var fontSize: CGFloat = 18
    @Binding var sending: Bool
    @Binding var focused: Bool
    @Binding var input: String
    let scope: [String]
    let pointSize: CGFloat
    let immersive: Bool
    @State private var review: Submission?
    @State private var feedback = ""
    @State private var showingKeys = false
    @State private var showingPad = false
    @State private var snippets = false
    @State private var liveKeys = false
    @State private var buffer = ""
    @State private var writer: Task<Void, Never>?
    @Environment(\.scenePhase) private var scene
    @State private var masked = false
    @State private var secret = ""
    @FocusState private var secretFocused: Bool
    private let mint = Color(red: 0.41, green: 0.95, blue: 0.8)
    private let keys = [("Esc", "\u{1b}"), ("Ctrl C", "\u{03}"), ("↑", "\u{1b}[A"),
                        ("↓", "\u{1b}[B"), ("←", "\u{1b}[D"), ("→", "\u{1b}[C")]
    private struct Submission: Identifiable {
        let id = UUID()
        let draft: String
        let suffix: String
        let label: String
        let usesDraft: Bool
    }
    private var canSend: Bool {
        writer == nil && !sending && !session.demoPreview && session.terminalInputScope == scope && session.canSendTerminalInput
    }
    private var tooLong: Bool {
        TerminalSubmission.bytes(input, suffix: "\r") > TerminalSubmission.limit
    }
    private var compact: Bool { heightClass == .compact && focused }

    var body: some View {
        VStack(spacing: 4) {
            if liveKeys {
                liveKeyboard
            } else if masked {
                maskedKeyboard
            } else {
                draftKeyboard
            }
        }
        .onChange(of: scene) { _, phase in if phase != .active { resetKeyboard() } }
        .sheet(isPresented: $snippets) { CommandSnippets(scope: scope, draft: $input) }
        .onDisappear { resetKeyboard() }
    }

    private func resetKeyboard() {
        writer?.cancel()
        writer = nil
        showingPad = false
        liveKeys = false
        masked = false
        secret = ""
        buffer = ""
        focused = false
    }

    private var padButton: some View {
        Button { showingPad.toggle() } label: {
            Image(systemName: "dpad").frame(width: 44, height: 44)
        }
        .accessibilityLabel("Directional pad").accessibilityIdentifier("terminal-pad")
        .popover(isPresented: $showingPad) {
            VStack {
                HStack {
                    Text("Keys go directly to Zed").font(.caption)
                    Button { showingPad = false } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44)
                    }.accessibilityLabel("Close directional pad").accessibilityIdentifier("close-terminal-pad")
                }
                TerminalPad { label, code in
                    if liveKeys { enqueue(code) }
                    else { stage(code, label: label, usesDraft: false) }
                }.disabled(!canSend && !liveKeys)
            }.padding(8).presentationCompactAdaptation(.popover)
        }
    }

    private var liveKeyboard: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label("Direct · keys go to Zed", systemImage: "bolt.fill").font(.caption.bold()).foregroundStyle(mint)
                Spacer()
                padButton
                Button("Done") { resetKeyboard() }.disabled(writer != nil).frame(minHeight: 44)
            }
            DirectKeyField { key in enqueue(key) }
                .frame(height: 40)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    Button("Tab") { enqueue("\t") }.frame(minWidth: 44, minHeight: 44)
                    ForEach(keys, id: \.0) { key in
                        Button(key.0) { enqueue(key.1) }.frame(minWidth: 48, minHeight: 44)
                    }
                }.font(.body.monospaced())
            }
        }.padding(.horizontal, 12).foregroundStyle(.white)
    }

    private func enqueue(_ key: String) {
        guard liveKeys, scene == .active, session.canSendTerminalInput, session.terminalInputScope == scope else { return }
        guard buffer.utf8.count + key.utf8.count <= 4096 else {
            feedback = "Input buffer full. Check the terminal before continuing."
            resetKeyboard()
            return
        }
        buffer += key
        guard writer == nil else { return }
        writer = Task { @MainActor in
            defer { if !Task.isCancelled { writer = nil } }
            while !buffer.isEmpty {
                do { try await Task.sleep(for: .milliseconds(45)) } catch { return }
                guard liveKeys, !Task.isCancelled, scene == .active else { return }
                let bytes = buffer
                buffer = ""
                let accepted = await session.sendTerminalInput(bytes, expected: scope)
                guard !Task.isCancelled else { return }
                if !accepted {
                    feedback = "Direct input paused. Check the terminal before continuing."
                    resetKeyboard()
                    return
                }
            }
        }
    }

    private var maskedKeyboard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Only use at a hidden password prompt. The desktop controls echo.").font(.caption)
            HStack {
                Button("Cancel") { resetKeyboard() }
                SecureField("Hidden input", text: $secret)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().focused($secretFocused)
                    .textFieldStyle(.roundedBorder).onAppear { secretFocused = true }
                Button("Send") {
                    let value = secret
                    resetKeyboard()
                    transmit(Submission(draft: value, suffix: "\r", label: "Send", usesDraft: false))
                }.disabled(!canSend || secret.isEmpty || TerminalSubmission.requiresReview(secret) ||
                           secret.contains("\t") || secret.utf8.count >= TerminalSubmission.limit)
            }.frame(minHeight: 44)
        }.padding(.horizontal).preferredColorScheme(.dark)
    }

    private var draftKeyboard: some View {
        VStack(spacing: 4) {
            if showingKeys && !compact && !immersive {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        key("Tab", suffix: "\t", usesDraft: true)
                            .accessibilityHint("Send your draft and Tab for completion")
                        ForEach(keys, id: \.0) { item in key(item.0, suffix: item.1, usesDraft: false) }
                        key("Type only", suffix: "", usesDraft: true)
                            .accessibilityHint("Send your draft without Return")
                    }
                }
            }
            if !compact && !immersive {
                HStack(spacing: 2) {
                    Button { showingKeys.toggle() } label: {
                        Label("Keys", systemImage: "command").font(.subheadline.bold())
                            .foregroundStyle(showingKeys ? mint : .white).frame(minHeight: 44)
                    }.accessibilityHint("Shows Tab, arrows, control keys and Type only")
                    padButton
                    Menu {
                        Button("Workspace snippets", systemImage: "text.badge.plus") {
                            focused = false
                            snippets = true
                        }
                        Button("Direct keys", systemImage: "bolt") { focused = false; liveKeys = true }
                            .disabled(!canSend)
                        Button("Hidden input", systemImage: "eye.slash") { focused = false; masked = true }
                            .disabled(!canSend)
                        Button("Remember this draft", systemImage: "bookmark") {
                            session.rememberTerminalCommand(input, scope: scope)
                        }.disabled(input.isEmpty || tooLong || TerminalSubmission.requiresReview(input))
                        if let items = session.terminalHistory[scope], !items.isEmpty {
                            Section("Saved in memory") {
                                ForEach(items, id: \.self) { item in
                                    Button(String(item.prefix(64))) { input = item }.disabled(!input.isEmpty)
                                }
                                Button("Clear saved commands", role: .destructive) { session.terminalHistory[scope] = nil }
                            }
                        }
                    } label: {
                        Image(systemName: "keyboard").frame(width: 44, height: 44)
                    }.accessibilityLabel("Terminal input modes")
                    Spacer(minLength: 0)
                    Text(session.demoPreview ? "Demo" : input.isEmpty ? "Draft" : "Draft · \(input.utf8.count) B")
                        .font(.caption.monospacedDigit()).foregroundStyle(mint).lineLimit(1)
                    if !input.isEmpty {
                        Button { input = "" } label: {
                            Image(systemName: "xmark.circle").frame(width: 44, height: 44)
                        }.accessibilityLabel("Clear terminal draft").accessibilityIdentifier("clear-terminal-draft")
                    }
                    VoiceDraftButton(text: $input, scope: scope.joined(separator: "."), technical: true)
                    if focused { hideKeyboard }
                }
            }
            if tooLong || !feedback.isEmpty {
                Text(tooLong ? "Over 16 KiB · Shorten input" : feedback)
                    .font(.caption).foregroundStyle(.orange)
            }
            HStack(alignment: .bottom, spacing: 6) {
                if immersive || compact { padButton }
                if compact || (immersive && focused) { hideKeyboard }
                else if !immersive {
                    Image(systemName: "chevron.right").font(.headline).foregroundStyle(mint)
                        .frame(height: 46).accessibilityHidden(true)
                }
                TerminalEditor(text: $input, focused: $focused, pointSize: max(pointSize, min(fontSize, 28)),
                               lines: compact ? 1 : 4)
                    .frame(maxWidth: .infinity).fixedSize(horizontal: false, vertical: true)
                    .overlay(alignment: .leading) {
                        if input.isEmpty {
                            Text("Type command…").font(.body.monospaced()).lineLimit(1)
                                .foregroundStyle(Color.white.opacity(0.67)).allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                Button { stage("\r", label: input.isEmpty ? "Enter" : "Run", usesDraft: true) } label: {
                    Group {
                        if sending { ProgressView().tint(.black) }
                        else { Text(input.isEmpty ? "Enter" : "Run").font(.subheadline.bold()) }
                    }.frame(minWidth: 60, minHeight: 44)
                }
                .background(mint, in: RoundedRectangle(cornerRadius: 7))
                .foregroundStyle(.black).opacity(canSend && !tooLong ? 1 : 0.55)
                .disabled(!canSend || tooLong).accessibilityIdentifier("run-terminal-draft")
            }
            .padding(5)
            .background(Color(red: 0.055, green: 0.096, blue: 0.13), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(focused ? mint : Color.white.opacity(0.32), lineWidth: 1))
        }
        .buttonStyle(.plain).foregroundStyle(.white)
        .padding(.horizontal, 10).padding(.bottom, 6)
        .onChange(of: input) { _, _ in feedback = "" }
        .alert(item: $review) { item in
            Alert(title: Text("Send multiple lines or control characters?"),
                  message: Text("These can run commands immediately in the selected terminal."),
                  primaryButton: .destructive(Text(item.label)) { transmit(item) }, secondaryButton: .cancel())
        }
    }

    private var hideKeyboard: some View {
        Button { focused = false } label: {
            Image(systemName: "keyboard.chevron.compact.down").frame(width: 44, height: 44)
        }.accessibilityLabel("Hide keyboard")
    }

    private func key(_ label: String, suffix: String, usesDraft: Bool) -> some View {
        Button { stage(suffix, label: label, usesDraft: usesDraft) } label: {
            Text(label).font(.system(.subheadline, design: .monospaced).weight(.medium))
                .padding(.horizontal, 8).frame(minWidth: 44, minHeight: 44)
                .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
        }.buttonStyle(.plain)
            .disabled(!canSend || (usesDraft && (tooLong || (suffix.isEmpty && input.isEmpty))))
    }

    private func stage(_ suffix: String, label: String, usesDraft: Bool) {
        let item = Submission(draft: usesDraft ? input : "", suffix: suffix, label: label, usesDraft: usesDraft)
        if TerminalSubmission.requiresReview(item.draft) { review = item }
        else { transmit(item) }
    }

    private func transmit(_ item: Submission) {
        guard canSend, !item.usesDraft || input == item.draft else { return }
        sending = true
        Task {
            defer { sending = false }
            let accepted = await session.sendTerminalInput(item.draft + item.suffix, expected: scope)
            guard session.terminalInputScope == scope else { return }
            if accepted && item.usesDraft {
                if input == item.draft { input = "" }
                else { feedback = "Previous draft sent · Check edits" }
            }
            if !accepted { feedback = "Check output before retrying" }
        }
    }
}

// Keep a sentinel so backspace reaches the delegate. Never echo or retain remote
// keystrokes here. Multiline paste must use the reviewed draft path.
private struct DirectKeyField: UIViewRepresentable {
    let send: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(send: send) }

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.text = " "
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.spellCheckingType = .no
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.inlinePredictionType = .no
        if #available(iOS 18.0, *) { field.writingToolsBehavior = .none }
        field.smartInsertDeleteType = .no
        field.keyboardAppearance = .dark
        field.delegate = context.coordinator
        field.accessibilityLabel = "Direct terminal input"
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.send = send
        if !field.isFirstResponder {
            DispatchQueue.main.async { [weak field] in
                if let field, field.window != nil { field.becomeFirstResponder() }
            }
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var send: (String) -> Void
        init(send: @escaping (String) -> Void) { self.send = send }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            send("\r")
            return false
        }

        func textField(_ field: UITextField, shouldChangeCharactersIn range: NSRange,
                       replacementString text: String) -> Bool {
            if text.isEmpty && range.length == 1 { send("\u{7f}") }
            else if text.count == 1 && !TerminalSubmission.requiresReview(text) { send(text) }
            else { field.text = " "; field.rightViewMode = .always
                let message = UILabel()
                message.text = "Paste in Draft mode"
                message.textColor = .systemOrange
                field.rightView = message
            }
            return false
        }
    }
}

struct TerminalTabs: View {
    @EnvironmentObject private var session: SessionManager
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                ForEach(session.terminals) { terminal in
                    let active = terminal.id == session.terminalSnapshot?.terminal.id
                    Button { Task { await session.loadTerminal(terminal) } } label: {
                        Text(terminal.title).font(.caption.monospaced().weight(.medium))
                            .lineLimit(1).frame(maxWidth: 168, minHeight: 44)
                            .foregroundStyle(active ? ZLTheme.focus : ZLTheme.muted)
                            .overlay(alignment: .bottom) {
                                if active { Rectangle().fill(ZLTheme.focus).frame(height: 2) }
                            }
                    }.accessibilityAddTraits(active ? .isSelected : [])
                }
            }.padding(.horizontal)
        }
    }
}

struct TerminalSearch: View {
    let output: String
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    static func matches(_ query: String, in output: String) -> [String] {
        guard !query.isEmpty else { return [] }
        return output.components(separatedBy: .newlines)
            .filter { $0.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        NavigationStack {
            let lines = Self.matches(query, in: output)
            List {
                if query.isEmpty {
                    Text("Search the current terminal screen and loaded scrollback.")
                } else if lines.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else {
                    Section("\(lines.count) matching lines") {
                        ForEach(lines.indices, id: \.self) { index in
                            Text(verbatim: lines[index]).font(.footnote.monospaced()).textSelection(.enabled)
                        }
                    }
                }
            }
            .navigationTitle("Find in output")
            .searchable(text: $query).autocorrectionDisabled().textInputAutocapitalization(.never)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
