import SwiftUI
import UIKit

struct RemoteImage: Identifiable, Hashable {
    enum Location: Hashable {
        case entry(Int, String)
        case file(String)
    }
    let scope: [String]
    let location: Location
    var id: Self { self }
    var method: String {
        switch location {
        case .entry: return "thread.image"
        case .file: return "project.image"
        }
    }
    var params: [String: Any] {
        switch location {
        case .entry(let index, let id): return ["entry_index": index, "image_id": id]
        case .file(let path): return ["path": path]
        }
    }
    var label: String {
        switch location {
        case .entry(let index, _): return "Image from message \(index + 1)"
        case .file(let path): return (path as NSString).lastPathComponent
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

    var body: some View {
        NavigationStack {
            ScrollView {
                if let snapshot = session.snapshot, session.state == .live {
                    let images = snapshot.entryMeta.enumerated().flatMap { offset, meta in
                        RemoteImage.entries(meta?.imageIDs ?? [], index: snapshot.entryStartIndex + offset,
                                            scope: session.operationScope)
                    }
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
    @State private var attempt = 0

    var body: some View {
        Group {
            if let image { content(image) }
            else if failed {
                if thumbnail { Label("Open image", systemImage: "photo") }
                else {
                    ContentUnavailableView {
                        Label("Image unavailable", systemImage: "photo")
                    } description: {
                        Text("Check the connection and exposure. PNG, JPEG and WebP up to 2 MiB and 16 megapixels are supported.")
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
            } catch { if !Task.isCancelled { failed = true } }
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
            LoadedImage(source: source, thumbnail: false) { image in
                ZoomableImage(image: image)
                    .toolbar {
                        Button { sharing = true } label: { Label("Save or share", systemImage: "square.and.arrow.up") }
                    }
                    .sheet(isPresented: $sharing) { ShareImage(image: image) }
            }
            .navigationTitle(source.label).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
        }
        .preferredColorScheme(.dark)
        .onChange(of: session.operationScope) { _, _ in dismiss() }
        .onChange(of: session.state) { _, state in if state != .live { dismiss() } }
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
