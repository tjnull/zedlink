import SwiftUI
import UIKit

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
    @State private var review: Submission?
    @State private var feedback = ""
    @State private var showingKeys = false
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
        !sending && !session.demoPreview && session.terminalInputScope == scope && session.canSendTerminalInput
    }
    private var tooLong: Bool {
        TerminalSubmission.bytes(input, suffix: "\r") > TerminalSubmission.limit
    }
    private var compact: Bool { heightClass == .compact && focused }

    var body: some View {
        VStack(spacing: 4) {
            if showingKeys && !compact {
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
            if !compact {
                HStack(spacing: 2) {
                    Button { showingKeys.toggle() } label: {
                        Label("Keys", systemImage: "command").font(.subheadline.bold())
                            .foregroundStyle(showingKeys ? mint : .white).frame(minHeight: 44)
                    }.accessibilityHint("Shows Tab, arrows, control keys and Type only")
                    Spacer(minLength: 0)
                    Text(session.demoPreview ? "Demo" : input.isEmpty ? "Draft" : "Draft · \(input.utf8.count) B")
                        .font(.caption.monospacedDigit()).foregroundStyle(mint).lineLimit(1)
                    if !input.isEmpty {
                        Button { input = "" } label: {
                            Image(systemName: "xmark.circle").frame(width: 44, height: 44)
                        }.accessibilityLabel("Clear terminal draft").accessibilityIdentifier("clear-terminal-draft")
                    }
                    VoiceDraftButton(text: $input, scope: scope.joined(separator: "."))
                    if focused { hideKeyboard }
                }
            }
            if tooLong || !feedback.isEmpty {
                Text(tooLong ? "Over 16 KiB · Shorten input" : feedback)
                    .font(.caption).foregroundStyle(.orange)
            }
            HStack(alignment: .bottom, spacing: 6) {
                if compact { hideKeyboard }
                else {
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
