import SwiftUI
import UIKit
import ImageIO
import UniformTypeIdentifiers

struct DroppedPhoto: Transferable {
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(importedContentType: .image) { data in
            DroppedPhoto(data: data)
        }
    }
}

struct DraftPhoto: Identifiable {
    let id = UUID()
    let image: UIImage
    let scope: [String]
    var replacing: UUID? = nil

    static let maxBytes = 32 * 1024 * 1024

    static func readFile(_ url: URL) throws -> Data {
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: maxBytes + 1), data.count <= maxBytes else {
            throw CocoaError(.fileReadTooLarge)
        }
        return data
    }

    static func decode(_ data: Data) -> UIImage? {
        guard data.count <= maxBytes else { return nil }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1600,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let pixels = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: pixels)
    }
}

struct DraftThumbnail: View {
    let attachment: PromptAttachment
    let edit: (UIImage) -> Void
    let remove: () -> Void
    @State private var preview: UIImage?

    var body: some View {
        HStack(spacing: 0) {
            Button {
                if let preview { edit(preview) }
            } label: {
                // A clipped aspect-fill image can still hit-test outside its frame.
                Rectangle().fill(ZLTheme.raised).frame(width: 60, height: 56)
                    .overlay {
                        if let preview {
                            Image(uiImage: preview).resizable().scaledToFill()
                        } else {
                            Image(systemName: "photo")
                        }
                    }
                    .clipped()
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "pencil").font(.caption.bold()).foregroundStyle(.white)
                            .padding(4).background(.black.opacity(0.65), in: Circle()).padding(3)
                    }
                    .contentShape(Rectangle())
                    .accessibilityElement(children: .ignore)
            }
            .accessibilityLabel("Edit attached image")
            .accessibilityIdentifier("edit-attachment")
            Button(action: remove) {
                Rectangle().fill(ZLTheme.raised).frame(width: 48, height: 56)
                    .overlay {
                        Image(systemName: "xmark.circle.fill").font(.title3)
                            .symbolRenderingMode(.hierarchical)
                    }
                    .contentShape(Rectangle())
                    .accessibilityElement(children: .ignore)
            }
            .accessibilityLabel("Remove attached image").accessibilityIdentifier("remove-attachment")
        }
        .buttonStyle(.plain).background(ZLTheme.raised, in: RoundedRectangle(cornerRadius: 12))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .task(id: attachment.id) { preview = UIImage(data: attachment.data) }
    }
}

struct ImageAnnotationView: View {
    let image: UIImage
    let cancel: () -> Void
    let attach: (Data) -> String?
    @State private var problem: String?
    @State private var strokes: [[CGPoint]] = []
    @State private var active: [CGPoint] = []

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Label("Draw on the photo to highlight details.", systemImage: "pencil.tip")
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                GeometryReader { geometry in
                    ZStack {
                        Image(uiImage: image).resizable().scaledToFit()
                        Canvas { context, size in
                            for points in strokes + [active] where points.count > 1 {
                                var path = Path()
                                path.move(to: CGPoint(x: points[0].x * size.width, y: points[0].y * size.height))
                                for point in points.dropFirst() {
                                    path.addLine(to: CGPoint(x: point.x * size.width, y: point.y * size.height))
                                }
                                context.stroke(path, with: .color(ZLTheme.danger), style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                            }
                        }
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                let point = CGPoint(x: min(max(value.location.x / max(geometry.size.width, 1), 0), 1),
                                                    y: min(max(value.location.y / max(geometry.size.height, 1), 0), 1))
                                active.append(point)
                            }
                            .onEnded { _ in if active.count > 1 { strokes.append(active) }; active = [] })
                    }
                    .clipped()
                }
                .aspectRatio(image.size.width / max(image.size.height, 1), contentMode: .fit)
                if let problem {
                    Label(problem, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(ZLTheme.warning)
                }
                HStack {
                    Button("Undo") { if !strokes.isEmpty { strokes.removeLast() } }.disabled(strokes.isEmpty)
                    Button("Clear") { strokes = []; active = [] }.disabled(strokes.isEmpty && active.isEmpty)
                    Spacer()
                    Button("Attach") {
                        guard let data = annotatedJPEG() else {
                            problem = "Couldn’t prepare this photo. Try a smaller image."
                            return
                        }
                        problem = attach(data)
                    }.buttonStyle(ZLPrimaryButtonStyle()).accessibilityIdentifier("attach-photo")
                }
            }
            .padding().background(ZLTheme.background)
            .navigationTitle("Review photo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel) } }
        }
    }

    private func annotatedJPEG() -> Data? {
        if strokes.isEmpty { return promptJPEG(image) }
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(1, 1600 / max(size.width, size.height))
        let outputSize = CGSize(width: size.width * scale, height: size.height * scale)
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: outputSize, format: format)
        let annotated = renderer.image { context in
            image.draw(in: CGRect(origin: .zero, size: outputSize))
            let path = UIBezierPath(); path.lineWidth = max(4, outputSize.width / 120)
            path.lineCapStyle = .round; path.lineJoinStyle = .round
            UIColor(ZLTheme.danger).setStroke()
            for points in strokes where points.count > 1 {
                path.move(to: CGPoint(x: points[0].x * outputSize.width, y: points[0].y * outputSize.height))
                for point in points.dropFirst() { path.addLine(to: CGPoint(x: point.x * outputSize.width, y: point.y * outputSize.height)) }
            }
            path.stroke()
            context.cgContext.flush()
        }
        return promptJPEG(annotated)
    }
}
