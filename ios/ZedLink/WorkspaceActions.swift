import SwiftUI

enum WorkspaceAction: String, CaseIterable, Identifiable {
    case edit, commit, branch, switchBranch = "switch", stash, apply, pull, push
    var id: String { rawValue }
    var title: String {
        switch self {
        case .edit: "Save to Zed"
        case .commit: "Commit staged changes"
        case .branch: "Create and switch branch"
        case .switchBranch: "Switch branch"
        case .stash: "Stash tracked changes"
        case .apply: "Apply newest stash"
        case .pull: "Pull and merge from origin"
        case .push: "Push to origin"
        }
    }
    var method: String {
        switch self {
        case .edit: "project.save"
        case .pull, .push: "changes.sync"
        default: "changes.git"
        }
    }
    var acceptsText: Bool { [.edit, .commit, .branch, .switchBranch].contains(self) }
}

struct WorkspaceActions: View {
    @EnvironmentObject private var session: SessionManager
    var file = false
    @State private var operation: WorkspaceOperation?
    private var choices: [WorkspaceAction] {
        WorkspaceAction.allCases.filter { file == ($0 == .edit) && session.capabilities.contains($0.method) }
    }
    var body: some View {
        if session.state == .live && !session.readOnly && !choices.isEmpty {
            Group {
                if file {
                    Button("Edit") { begin(.edit) }
                        .disabled(!session.previewReadable || session.previewTruncated || session.previewRevision == nil)
                } else {
                    Menu("Git") {
                        ForEach(choices) { action in Button(action.title) { begin(action) } }
                    }.disabled(session.changesRevision == nil)
                }
            }.sheet(item: $operation) { item in WorkspaceOperationSheet(item: item) }
        }
    }
    private func begin(_ action: WorkspaceAction) {
        guard let revision = file ? session.previewRevision : session.changesRevision else { return }
        operation = WorkspaceOperation(action: action, scope: session.operationScope, revision: revision,
                                       target: file ? session.previewTitle : session.changesBranch,
                                       original: file ? session.previewContent : "")
    }
}

struct WorkspaceOperation: Identifiable {
    let id = UUID()
    let action: WorkspaceAction
    let scope: [String]
    let revision: String
    let target: String
    let original: String
}

private struct WorkspaceOperationSheet: View {
    @EnvironmentObject private var session: SessionManager
    @Environment(\.dismiss) private var dismiss
    let item: WorkspaceOperation
    @State private var text: String
    @State private var busy = false
    @State private var confirm = false
    @State private var error = ""
    init(item: WorkspaceOperation) {
        self.item = item
        _text = State(initialValue: item.original)
    }
    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text(item.target).font(.headline.monospaced())
                if item.action.acceptsText {
                    Text(item.action == .edit ? "File content" : item.action == .commit ? "Commit message" : "Branch name")
                    TextEditor(text: $text).textInputAutocapitalization(.never)
                        .autocorrectionDisabled().font(.body.monospaced())
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.secondary))
                        .disabled(busy || !error.isEmpty)
                }
                if !error.isEmpty { Text(error).foregroundStyle(ZLTheme.warning) }
                if busy { ProgressView("Waiting for desktop Zed…") }
                Button(item.action.title) { confirm = true }.buttonStyle(.borderedProminent)
                    .disabled(busy || !error.isEmpty || item.scope != session.operationScope ||
                              (item.action.acceptsText && text == item.original) || text.utf8.count > 262144)
                Spacer()
            }.padding().navigationTitle(item.action == .edit ? "Edit file" : "Git")
                .toolbar { Button("Close") { dismiss() }.disabled(busy) }
                .interactiveDismissDisabled(busy || text != item.original)
                .confirmationDialog("Confirm on \(session.profile?.name ?? "desktop")", isPresented: $confirm, titleVisibility: .visible) {
                    Button(item.action.title, role: .destructive) {
                        busy = true
                        Task {
                            defer { busy = false }
                            do { try await session.performWorkspaceOperation(item, text: text); dismiss() }
                            catch { self.error = error.localizedDescription + " Check desktop Zed before trying again." }
                        }
                    }
                }
        }
    }
}
