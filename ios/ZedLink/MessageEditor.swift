import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Inspect clipboard contents only after a user-initiated paste.
final class MessageTextView: UITextView {
    var onPasteImage: (() -> Void)?
    var pasteboard: UIPasteboard = .general

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)), isEditable, pasteboard.hasImages { return true }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        guard isEditable else { return }
        if let onPasteImage, pasteboard.hasImages || Self.imageProvider(in: pasteboard.itemProviders) != nil {
            onPasteImage()
        } else {
            super.paste(sender)
        }
    }

    static func imageProvider(in items: [NSItemProvider]) -> NSItemProvider? {
        items.first { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }
    }

    static func pastedImage(from board: UIPasteboard) async -> UIImage? {
        let revision = board.changeCount
        if let provider = imageProvider(in: board.itemProviders) {
            // A copied screenshot may offer only an encoded image representation.
            let type = provider.registeredTypeIdentifiers.first {
                UTType($0)?.conforms(to: .image) == true
            } ?? UTType.image.identifier
            let data: Data? = await withCheckedContinuation { continuation in
                provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
                    continuation.resume(returning: data)
                }
            }
            if let data, let decoded = await Task.detached(priority: .userInitiated, operation: {
                DraftPhoto.decode(data)
            }).value {
                return decoded
            }
        }
        return board.changeCount == revision ? board.image : nil
    }
}

struct MessageEditor: UIViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    let lines: Int
    let onPasteImage: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> MessageTextView {
        let view = MessageTextView()
        view.delegate = context.coordinator
        view.backgroundColor = .clear
        view.textColor = .label
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.textContainer.lineFragmentPadding = 0
        view.textContainerInset = UIEdgeInsets(top: 10, left: 0, bottom: 8, right: 0)
        view.autocorrectionType = .no
        view.spellCheckingType = .no
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.returnKeyType = .default
        view.accessibilityIdentifier = "composer"
        view.accessibilityLabel = "Message to agent"
        view.accessibilityHint = "Return adds a line. Paste a screenshot to review it before attaching."
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateUIView(_ view: MessageTextView, context: Context) {
        context.coordinator.owner = self
        view.onPasteImage = onPasteImage
        if view.markedTextRange == nil, view.text != text {
            view.text = text
            view.selectedRange = NSRange(location: text.utf16.count, length: 0)
            view.scrollRangeToVisible(view.selectedRange)
        }
        if focused && !view.isFirstResponder && view.window != nil { view.becomeFirstResponder() }
        if !focused && view.isFirstResponder { view.resignFirstResponder() }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: MessageTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let height = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let cap = ceil((uiView.font?.lineHeight ?? 22) * CGFloat(lines)) + 18
        return CGSize(width: width, height: max(44, min(height, cap)))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var owner: MessageEditor
        init(_ owner: MessageEditor) { self.owner = owner }
        func textViewDidBeginEditing(_ view: UITextView) { owner.focused = true }
        func textViewDidEndEditing(_ view: UITextView) { owner.focused = false }
        func textViewDidChange(_ view: UITextView) {
            owner.text = view.text
            view.invalidateIntrinsicContentSize()
        }
    }
}
