import SwiftUI

struct LinkedProjectFile: Identifiable {
    let path: String
    let scope: [String]
    let id = UUID()
}

struct ProjectLinkPreview: View {
    @EnvironmentObject private var session: SessionManager
    @Environment(\.dismiss) private var dismiss
    let file: LinkedProjectFile
    @State private var result: (String, Bool)?
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                Text(file.path).font(.caption.monospaced()).foregroundStyle(ZLTheme.muted)
                    .textSelection(.enabled).padding(.horizontal)
                if let result {
                    if ["html", "htm"].contains((file.path as NSString).pathExtension.lowercased()) {
                        Text("HTML source · For an interactive preview, share the development server from desktop ZedLink.")
                            .font(.footnote).padding(.horizontal)
                    }
                    CodeReviewView(content: result.0, title: file.path, truncated: result.1)
                } else if failed {
                    ContentUnavailableView {
                        Label("File unavailable", systemImage: "doc.badge.ellipsis")
                    } description: {
                        Text("Check that this is a visible text file in the current project. Hidden, ignored or moved files can’t be opened.")
                    } actions: {
                        Button("Retry") { attempt += 1 }
                    }
                } else { ProgressView("Opening project file") }
            }
            .navigationTitle("Project file").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
        .task(id: attempt) {
            failed = false
            do { result = try await session.linkedText(file) }
            catch { failed = true }
        }
        .onChange(of: session.operationScope) { _, _ in dismiss() }
    }
}
