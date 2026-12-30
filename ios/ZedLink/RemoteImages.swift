import SwiftUI
import UIKit

enum LocalPage {
    static func accepts(_ url: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = parts.host?.lowercased(), ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host),
              parts.user == nil, parts.password == nil,
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return false }
        return parts.port.map { (1...65535).contains($0) } ?? true
    }

    private static let host = #"(?:localhost|127\.0\.0\.1|\[::1\])"#
    private static let pattern = try! NSRegularExpression(
        pattern: #"(?i)(?<![\w./@:-])(?:https?://\#(host)(?::[0-9]{1,5})?|\#(host):[0-9]{1,5})(?=[/?#\s)\],;!>\x22'`]|\.(?![\w.-])|$)(?:[/?#][^\s<>\x22'`)]*)?"#)

    static func links(in text: String) -> [URL] {
        guard text.contains("127.0.0.1") || text.contains("[::1]") || text.localizedCaseInsensitiveContains("localhost") else { return [] }
        var pages: [URL] = []
        for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            var raw = String(text[range])
            while let last = raw.last, ".,;!".contains(last) { raw.removeLast() }
            if !raw.contains("://") { raw = "http://" + raw }
            guard raw.utf8.count <= 2048, let url = URL(string: raw), accepts(url), !pages.contains(url) else { continue }
            pages.append(url)
            if pages.count == 6 { break }
        }
        return pages
    }
}

struct RemoteImage: Identifiable, Hashable {
    enum Location: Hashable {
        case entry(Int, String)
        case file(String)
        case page(URL)
    }
    let scope: [String]
    let location: Location
    var id: Self { self }
    var method: String {
        switch location {
        case .entry: return "thread.image"
        case .file: return "project.image"
        case .page: return "page.preview"
        }
    }
    var params: [String: Any] {
        switch location {
        case .entry(let index, let id): return ["entry_index": index, "image_id": id]
        case .file(let path): return ["path": path]
        case .page(let url): return ["url": url.absoluteString]
        }
    }
    var label: String {
        switch location {
        case .entry(let index, _): return "Image from message \(index + 1)"
        case .file(let path): return (path as NSString).lastPathComponent
        case .page(let url): return url.absoluteString
        }
    }
    static func supports(_ path: String) -> Bool {
        ["png", "jpg", "jpeg", "webp"].contains((path as NSString).pathExtension.lowercased())
    }
    static func entries(_ ids: [String], index: Int, scope: [String]) -> [RemoteImage] {
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }.map {
            RemoteImage(scope: scope, location: .entry(index, $0))
        }
    }
    private static let imageLink = try! NSRegularExpression(
        pattern: #"\]\([ \t]*(?:<([^>\r\n]{1,3072})>|([^()\s]{1,3072}))(?:[ \t]+\x22[^\x22\r\n]*\x22)?[ \t]*\)"#)

    static func projectPath(_ target: String) -> String? {
        guard let path = relativeFile(target), supports(path) else { return nil }
        return path
    }

    static func relativeFile(_ target: String) -> String? {
        guard var path = target.removingPercentEncoding, path.utf8.count <= 1024,
              !path.contains(where: { ":\\?#".contains($0) }),
              !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        if path.hasPrefix("./") { path.removeFirst(2) }
        guard path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({
                  !$0.isEmpty && !$0.hasPrefix(".")
              }) else { return nil }
        return path
    }

    // Only relative project links go through the existing desktop file policy.
    // Never fetch an arbitrary URL or resolve it against the gateway origin.
    static func linkedFiles(in text: String, scope: [String]) -> [RemoteImage] {
        guard text.contains("](") else { return [] }
        var files: [RemoteImage] = []
        var seen = Set<String>()
        for match in imageLink.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            let group = match.range(at: 1).location == NSNotFound ? 2 : 1
            guard let range = Range(match.range(at: group), in: text),
                  let path = projectPath(String(text[range])), seen.insert(path).inserted else { continue }
            files.append(RemoteImage(scope: scope, location: .file(path)))
            if files.count == 8 { break }
        }
        return files
    }

    static func decode(_ response: [String: Any]) -> Data? {
        guard let mime = response["mime_type"] as? String,
              ["image/png", "image/jpeg", "image/webp"].contains(mime),
              let encoded = response["data"] as? String, encoded.utf8.count <= 2_796_204,
              let bytes = Data(base64Encoded: encoded), !bytes.isEmpty, bytes.count <= 2_097_152 else { return nil }
        return bytes
    }
}

struct ConversationImages: View {
    @EnvironmentObject private var session: SessionManager
    @Environment(\.dismiss) private var dismiss

    private func gallery(_ snapshot: ThreadSnapshot) -> [RemoteImage] {
        var result: [RemoteImage] = []
        var seen = Set<RemoteImage>()
        let scope = session.operationScope
        for (offset, text) in snapshot.entries.enumerated() {
            if session.capabilities.contains("thread.image"), snapshot.entryMeta.indices.contains(offset) {
                result += RemoteImage.entries(snapshot.entryMeta[offset]?.imageIDs ?? [],
                                              index: snapshot.entryStartIndex + offset, scope: scope)
            }
            if session.capabilities.contains("project.image") {
                result += RemoteImage.linkedFiles(in: text, scope: scope).filter { seen.insert($0).inserted }
            }
        }
        return result
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                if let snapshot = session.snapshot, session.state == .live {
                    let images = gallery(snapshot)
                    if snapshot.hasOlderEntries {
                        Button("Load earlier messages") { Task { await session.loadEarlierHistory() } }
                    }
                    if images.isEmpty {
                        ContentUnavailableView("No images in loaded messages", systemImage: "photo")
                    } else {
                        ImageGrid(images: images).padding()
                    }
                }
            }
            .navigationTitle("Conversation images")
            .toolbar { Button("Done") { dismiss() } }
        }
        .onChange(of: session.operationScope) { _, _ in dismiss() }
    }
}

struct ImageGrid: View {
    let images: [RemoteImage]
    @State private var selection: RemoteImage?

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: images.count == 1 ? 240 : 134))], spacing: 10) {
            ForEach(images) { source in
                Button { selection = source } label: {
                    LoadedImage(source: source, thumbnail: true) { image in
                        Image(uiImage: image).resizable().scaledToFit()
                    }
                    .frame(maxWidth: .infinity).frame(height: images.count == 1 ? 196 : 126)
                    .background(.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 14))
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                }.buttonStyle(.plain).accessibilityLabel(source.label)
            }
        }
        .fullScreenCover(item: $selection) { ImageViewer(source: $0) }
    }
}

private struct LoadedImage<Content: View>: View {
    @EnvironmentObject private var session: SessionManager
    let source: RemoteImage
    let thumbnail: Bool
    let content: (UIImage) -> Content
    @State private var image: UIImage?
    @State private var failed = false
    @State private var pageIssue = ""
    @State private var attempt = 0

    var body: some View {
        Group {
            if let image { content(image) }
            else if failed {
                if thumbnail { Label("Open image", systemImage: "photo") }
                else {
                    ContentUnavailableView {
                        Label(source.method == "page.preview" ? "Page unavailable" : "Image unavailable", systemImage: "photo")
                    } description: {
                        if case .file = source.location {
                            Text("The image must be a visible file in this shared project. Check project access and whether the file was moved or ignored. PNG, JPEG and WebP up to 2 MiB and 16 megapixels are supported.")
                        } else {
                            Text(source.method == "page.preview" ? pageIssue : "Check the connection and exposure. PNG, JPEG and WebP up to 2 MiB and 16 megapixels are supported.")
                        }
                    } actions: {
                        Button("Retry") { attempt += 1 }
                    }
                }
            } else { ProgressView("Loading image") }
        }
        .task(id: attempt) {
            failed = false
            do {
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("--zedlink-image-demo") {
                    image = UIImage(systemName: "photo.fill")
                    return
                }
                #endif
                let data = try await session.fetchImage(source, thumbnail: thumbnail)
                guard let decoded = UIImage(data: data) else { failed = true; return }
                image = decoded
            } catch {
                guard !Task.isCancelled else { return }
                pageIssue = (error as? GatewayFailure)?.localizedDescription ??
                    "Check the connection, update the gateway and enable project access in Zed."
                failed = true
            }
        }
    }
}

struct ImageViewer: View {
    @EnvironmentObject private var session: SessionManager
    @Environment(\.dismiss) private var dismiss
    let source: RemoteImage
    @State private var sharing = false
    var body: some View {
        NavigationStack {
            Group {
                if case .page(let url) = source.location {
                    DesktopPreview(source: source, url: url)
                } else {
                    LoadedImage(source: source, thumbnail: false) { image in
                        ZoomableImage(image: image)
                            .toolbar {
                                Button { sharing = true } label: { Label("Save or share", systemImage: "square.and.arrow.up") }
                            }
                            .sheet(isPresented: $sharing) { ShareImage(image: image) }
                    }
                }
            }
            .navigationTitle(source.method == "page.preview" ? "Page preview" : source.label)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
        }
        .preferredColorScheme(.dark)
        .onChange(of: session.operationScope) { _, _ in dismiss() }
        .onChange(of: session.state) { _, state in if state != .live { dismiss() } }
    }
}

private struct DesktopPreview: View {
    struct Control: Decodable {
        let label: String
        let kind: String
        let options: [String]
    }
    @EnvironmentObject private var session: SessionManager
    let source: RemoteImage
    let url: URL
    @State private var image: UIImage?
    @State private var path = ""
    @State private var frame: String?
    @State private var controls: [Control] = []
    @State private var busy = false
    @State private var issue = ""
    @State private var sharing = false

    var body: some View {
        VStack(spacing: 8) {
            Text(frame == nil ? url.absoluteString : (url.host ?? "Desktop") + path)
                .font(.caption.monospaced()).lineLimit(2).truncationMode(.middle)
            if let image {
                ZoomableImage(image: image).id(ObjectIdentifier(image))
                    .accessibilityLabel("Desktop page. Pinch or double tap to zoom.")
                    .sheet(isPresented: $sharing) { ShareImage(image: image) }
                if frame != nil {
                    HStack(spacing: 6) {
                        Button("Back", systemImage: "chevron.left") { send(["action": "back"]) }
                        Button("Forward", systemImage: "chevron.right") { send(["action": "forward"]) }
                        Button("Home", systemImage: "house") { send(["action": "home"]) }
                        Spacer()
                        Button("Up", systemImage: "arrow.up") { send(["action": "scroll", "direction": -1]) }
                        Button("Down", systemImage: "arrow.down") { send(["action": "scroll", "direction": 1]) }
                    }.buttonStyle(.bordered).controlSize(.large).labelStyle(.iconOnly)
                    Text("Actions run on your desktop. Use test data only.").font(.caption).foregroundStyle(.secondary)
                    if !controls.isEmpty {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 6) {
                                ForEach(controls.indices, id: \.self) { index in
                                    PageControl(control: controls[index], index: index, send: send)
                                }
                            }.id(frame)
                        }.frame(maxHeight: 200)
                    }
                } else if !busy { Text("Read-only desktop snapshot").font(.caption).foregroundStyle(.secondary) }
            } else if !issue.isEmpty {
                ContentUnavailableView("Preview unavailable", systemImage: "macwindow", description: Text(issue))
            } else { Spacer() }
        }
        .padding(.horizontal)
        .disabled(busy)
        .overlay { if busy { ProgressView().padding().background(.regularMaterial, in: Capsule()) } }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if image != nil { Button("Save or share", systemImage: "square.and.arrow.up") { sharing = true }.disabled(busy) }
                Button("Refresh", systemImage: "arrow.clockwise") { send([:]) }.disabled(busy)
            }
        }
        .task { await load([:]) }
    }

    private func send(_ command: [String: Any]) {
        let expected = frame
        Task {
            guard !busy, frame == expected else { return }
            await load(command)
        }
    }

    @MainActor private func load(_ command: [String: Any]) async {
        guard !busy, command.isEmpty || frame != nil else { return }
        busy = true
        defer { busy = false }
        var request = command
        if !command.isEmpty { request["frame"] = frame }
        frame = nil
        controls = []
        issue = ""
        do {
            let response = try await session.pagePreview(source, command: request)
            guard let bytes = RemoteImage.decode(response), let preview = UIImage(data: bytes) else {
                throw URLError(.cannotDecodeContentData)
            }
            image = preview
            if response["interactive"] as? Bool == true, let rows = response["controls"] {
                controls = try JSONDecoder().decode([Control].self, from: JSONSerialization.data(withJSONObject: rows))
                path = response["path"] as? String ?? "/"
                frame = response["frame"] as? String
            }
        } catch {
            image = nil
            issue = command.isEmpty ? error.localizedDescription : "Action unconfirmed. Refresh to check the page before trying again."
        }
    }
}

private struct PageControl: View {
    let control: DesktopPreview.Control
    let index: Int
    let send: ([String: Any]) -> Void
    @State private var value = ""

    var body: some View {
        switch control.kind {
        case "text":
            HStack {
                TextField(control.label, text: $value).textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Set") { send(["action": "text", "index": index, "value": value]) }
                    .frame(minHeight: 44).disabled(value.utf8.count > 1024)
                    .accessibilityLabel("Set " + control.label)
            }
        case "select":
            Menu(control.label) {
                ForEach(control.options.indices, id: \.self) { option in
                    Button(control.options[option]) { send(["action": "select", "index": index, "option": option]) }
                }
            }.frame(minHeight: 44)
        case "link", "click":
            Button {
                send(["action": "click", "index": index])
            } label: {
                Label(control.label, systemImage: control.kind == "link" ? "link" : "hand.tap")
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
        default: EmptyView()
        }
    }
}

private struct ShareImage: UIViewControllerRepresentable {
    let image: UIImage
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [image], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private struct ZoomableImage: UIViewRepresentable {
    let image: UIImage
    final class Canvas: UIScrollView, UIScrollViewDelegate {
        let photo = UIImageView()
        private var viewport: CGSize = .zero
        override func layoutSubviews() {
            super.layoutSubviews()
            guard viewport != bounds.size, bounds.width > 0, bounds.height > 0 else { return }
            viewport = bounds.size
            zoomScale = 1
            photo.frame = CGRect(origin: .zero, size: viewport)
            contentSize = viewport
        }
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { photo }
        @objc func toggleZoom(_ tap: UITapGestureRecognizer) {
            if zoomScale > 1 { setZoomScale(1, animated: true); return }
            let point = tap.location(in: photo)
            zoom(to: CGRect(x: point.x - bounds.width / 4, y: point.y - bounds.height / 4,
                            width: bounds.width / 2, height: bounds.height / 2), animated: true)
        }
    }
    func makeUIView(context: Context) -> Canvas {
        let canvas = Canvas()
        canvas.delegate = canvas
        canvas.maximumZoomScale = 8
        canvas.photo.image = image
        canvas.photo.contentMode = .scaleAspectFit
        canvas.addSubview(canvas.photo)
        let tap = UITapGestureRecognizer(target: canvas, action: #selector(Canvas.toggleZoom(_:)))
        tap.numberOfTapsRequired = 2
        canvas.addGestureRecognizer(tap)
        return canvas
    }
    func updateUIView(_ view: Canvas, context: Context) {}
}
