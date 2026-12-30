import SwiftUI
import UIKit

struct PublishedPage: Identifiable {
    let url: URL
    let interactive: Bool
    var id: URL { url }

    init?(_ row: [String: Any]) {
        guard let text = row["url"] as? String, let url = URL(string: text), LocalPage.accepts(url),
              url.query == nil, url.fragment == nil else { return nil }
        self.url = url
        interactive = row["interactive"] as? Bool == true
    }
}

struct DesktopPreviews: View {
    @EnvironmentObject private var session: SessionManager
    @Environment(\.scenePhase) private var phase
    @State private var pages: [PublishedPage] = []
    @State private var devices: [String] = []
    @State private var preview: RemoteImage?
    @State private var unavailable = false
    @State private var loaded = false
    private var active: Bool { phase == .active && session.state == .live && !session.readOnly }

    var body: some View {
        Section {
            if session.selectedThreadID == nil {
                Text("Open a shared conversation to view desktop previews.")
            } else if unavailable {
                Text("Preview list unavailable. Check the desktop publisher.")
            } else if devices.isEmpty && pages.isEmpty {
                Text(loaded ? "No pages or simulators shared in this project." : "Looking for shared previews…")
            }
            ForEach(pages) { page in
                Button {
                    preview = RemoteImage(scope: session.operationScope, location: .page(page.url))
                } label: {
                    Label {
                        VStack(alignment: .leading) {
                            Text(page.url.absoluteString).font(.subheadline.monospaced()).lineLimit(2)
                            Text(page.interactive ? "Interactive" : "View only").font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: { Image(systemName: "globe") }
                }
            }
            ForEach(devices, id: \.self) { platform in
                NavigationLink {
                    SimulatorScreen(platform: platform, scope: session.operationScope)
                } label: {
                    Label(platform == "ios" ? "iOS Simulator" : "Android emulator", systemImage: "iphone")
                }
            }
        } header: { Text("Desktop previews") }
        footer: { Text("Only services shared by this workspace appear here.").font(.caption) }
        .fullScreenCover(item: $preview) { ImageViewer(source: $0) }
        .task(id: session.operationScope + [String(active)]) {
            pages = []; devices = []; loaded = false; unavailable = false
            guard active, session.selectedThreadID != nil else { return }
            let scope = session.operationScope
            while !Task.isCancelled {
                do {
                    let result = try await session.desktopPreview(scope)
                    try Task.checkCancellation()
                    pages = (result["pages"] as? [[String: Any]] ?? []).compactMap(PublishedPage.init)
                    devices = (result["simulators"] as? [String] ?? []).filter { ["ios", "android"].contains($0) }
                    unavailable = false
                    loaded = true
                } catch {
                    guard !Task.isCancelled else { return }
                    pages = []; devices = []; unavailable = true
                }
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
            }
        }
    }
}

enum SimulatorGesture {
    static func request(from start: CGPoint, to end: CGPoint, size: CGSize, frame: String) -> [String: Any]? {
        guard size.width > 0, size.height > 0, !frame.isEmpty,
              [start, end].allSatisfy({ (0...size.width).contains($0.x) && (0...size.height).contains($0.y) }) else { return nil }
        var command: [String: Any] = ["frame": frame, "action": "tap", "x": Double(start.x / size.width),
                                     "y": Double(start.y / size.height)]
        if hypot(end.x - start.x, end.y - start.y) > 10 {
            command["action"] = "swipe"
            command["end_x"] = Double(end.x / size.width)
            command["end_y"] = Double(end.y / size.height)
        }
        return command
    }
}

private struct SimulatorScreen: View {
    @EnvironmentObject private var session: SessionManager
    @Environment(\.scenePhase) private var phase
    let platform: String
    let scope: [String]
    @State private var image: UIImage?
    @State private var frame: String?
    @State private var issue = ""
    @State private var busy = false
    @State private var touch = false
    @State private var auto = false
    @GestureState private var dragging = false
    private var active: Bool {
        phase == .active && scope == session.operationScope && !session.readOnly && session.state == .live
    }
    var body: some View {
        VStack(spacing: 12) {
            if active, let image {
                Image(uiImage: image).resizable().scaledToFit()
                    .overlay {
                        GeometryReader { geo in
                            Color.clear.contentShape(Rectangle())
                                .gesture(DragGesture(minimumDistance: 0)
                                    .updating($dragging) { _, value, _ in value = true }
                                    .onEnded { drag in
                                        guard touch, let frame, !busy,
                                              let request = SimulatorGesture.request(from: drag.startLocation,
                                                  to: drag.location, size: geo.size, frame: frame) else { return }
                                        Task { await fetch(request) }
                                    })
                                .id(frame)
                        }
                    }
                    .accessibilityLabel("Remote simulator screen")
            } else if !busy {
                ContentUnavailableView("Preview unavailable", systemImage: "iphone.slash")
            }
            if !issue.isEmpty { Text(issue).font(.footnote).foregroundStyle(ZLTheme.warning) }
            Text(touch ? "Tap or swipe on the remote simulator" : "View only").font(.caption)
            Toggle("Refresh every 3 seconds", isOn: $auto)
                .disabled(!active || image == nil)
        }
        .padding()
        .onDisappear { auto = false; frame = nil; image = nil; touch = false }
        .overlay { if busy { ProgressView().padding().background(.regularMaterial, in: Capsule()) } }
        .navigationTitle(platform == "ios" ? "iOS Simulator" : "Android emulator")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("Refresh", systemImage: "arrow.clockwise") { Task { await fetch([:]) } }.disabled(!active || busy)
        }
        .task(id: active) {
            guard active else { auto = false; frame = nil; image = nil; touch = false; return }
            await fetch([:])
        }
        .task(id: auto) {
            while auto && active && !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                if !dragging && !busy { await fetch([:]) }
            }
        }
    }

    private func fetch(_ request: [String: Any]) async {
        guard active, !busy, request.isEmpty || (touch && frame != nil && request["frame"] as? String == frame) else { return }
        busy = true
        frame = nil
        issue = ""
        defer { busy = false }
        do {
            let result = try await session.desktopPreview(scope, platform: platform, gesture: request)
            guard active, let data = RemoteImage.decode(result), let captured = UIImage(data: data),
                  let next = result["frame"] as? String else { throw GatewayFailure.invalidResponse }
            image = captured
            frame = next
            touch = result["touch"] as? Bool == true
        } catch {
            auto = false; touch = false; image = nil
            issue = request.isEmpty ? "Check the publisher or refresh." : "Gesture unconfirmed. Refresh before trying again."
        }
    }
}
