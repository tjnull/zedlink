import UIKit
import UniformTypeIdentifiers
import ImageIO

final class ShareViewController: UIViewController {
    private let status = UILabel()
    private let save = UIButton(configuration: .filled())
    private let preview = UIImageView()
    private var pending: SharedDraft?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let title = UILabel()
        title.text = "Share to ZedLink"
        title.font = .preferredFont(forTextStyle: .title2)
        title.adjustsFontForContentSizeCategory = true
        let caption = UILabel()
        caption.text = "Open a conversation in ZedLink and choose + → Shared items. Nothing is sent until you review and send."
        caption.textColor = .secondaryLabel
        caption.font = .preferredFont(forTextStyle: .footnote)
        caption.numberOfLines = 0
        status.numberOfLines = 0
        status.font = .preferredFont(forTextStyle: .body)
        status.text = "Preparing…"
        preview.contentMode = .scaleAspectFit
        preview.isHidden = true
        let cancel = UIButton(configuration: .plain())
        cancel.setTitle("Cancel", for: .normal)
        cancel.addAction(UIAction { [weak self] _ in
            self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
        }, for: .touchUpInside)
        save.setTitle("Save to shared items", for: .normal)
        save.isEnabled = false
        save.addAction(UIAction { [weak self] _ in self?.commit() }, for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [title, preview, status, caption, save, cancel])
        stack.axis = .vertical
        stack.spacing = 14
        let scroll = UIScrollView()
        view.addSubview(scroll)
        scroll.addSubview(stack)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        let frame = scroll.frameLayoutGuide
        let content = scroll.contentLayoutGuide
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -22),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
            stack.widthAnchor.constraint(equalTo: frame.widthAnchor, constant: -44),
            preview.heightAnchor.constraint(lessThanOrEqualToConstant: 220),
            save.heightAnchor.constraint(greaterThanOrEqualToConstant: 48)
        ])
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        guard providers.count == 1, let provider = providers.first else {
            status.text = ShareInbox.Failure.invalid.localizedDescription
            return
        }
        load(provider)
    }

    private func load(_ provider: NSItemProvider) {
        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { [weak self] url, _ in
                let data = url.flatMap { Self.thumbnail($0) }
                Task { @MainActor in self?.show(data.map { SharedDraft(jpeg: $0) }) }
            }
        } else if provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) ||
                    provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) ||
                    provider.registeredTypeIdentifiers.contains(where: { UTType($0)?.conforms(to: .data) == true &&
                        UTType($0)?.conforms(to: .url) != true && $0 != UTType.plainText.identifier &&
                        $0 != UTType.utf8PlainText.identifier }) && !provider.canLoadObject(ofClass: NSString.self) {
            let type = provider.registeredTypeIdentifiers.first { id in
                guard let type = UTType(id) else { return false }
                return type.conforms(to: .data) && !type.conforms(to: .url)
            } ?? UTType.fileURL.identifier
            if type == UTType.fileURL.identifier {
                provider.loadItem(forTypeIdentifier: type, options: nil) { [weak self] value, _ in
                    let item = (value as? URL).flatMap { SharedDocument.read($0, requireScope: true) }
                    Task { @MainActor in self?.show(item) }
                }
            } else {
                provider.loadFileRepresentation(forTypeIdentifier: type) { [weak self] url, _ in
                    let item = url.flatMap { SharedDocument.read($0) }
                    Task { @MainActor in self?.show(item) }
                }
            }
        } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            provider.loadObject(ofClass: NSURL.self) { [weak self] value, _ in
                let url = value as? URL
                Task { @MainActor in
                    guard let url, ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
                          url.host != nil, url.user == nil, url.password == nil else { self?.show(nil); return }
                    self?.show(SharedDraft(text: url.absoluteString))
                }
            }
        } else {
            provider.loadObject(ofClass: NSString.self) { [weak self] value, _ in
                let text = value as? String
                Task { @MainActor in self?.show(text.map { SharedDraft(text: $0) }) }
            }
        }
    }

    private nonisolated static func thumbnail(_ file: URL) -> Data? {
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 32 * 1024 * 1024,
              let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: 1400]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        for quality in [0.82, 0.6, 0.4] {
            let data = NSMutableData()
            guard let encoder = CGImageDestinationCreateWithData(data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(encoder, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            if CGImageDestinationFinalize(encoder), data.length <= 1_048_576 { return data as Data }
        }
        return nil
    }

    private func show(_ item: SharedDraft?) {
        guard let item, item.valid else { status.text = ShareInbox.Failure.invalid.localizedDescription; return }
        pending = item
        status.text = item.jpeg == nil ? item.text : "One photo"
        if let data = item.jpeg { preview.image = UIImage(data: data); preview.isHidden = false }
        save.isEnabled = true
    }

    private func commit() {
        guard let pending else { return }
        do {
            try ShareInbox().save(pending)
            save.isEnabled = false
            extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
        } catch { status.text = error.localizedDescription }
    }
}
