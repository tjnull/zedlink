import SwiftUI

enum WorkspaceSideTool: String { case terminal = "Terminal", files = "Files" }

struct WorkspaceSidePanel: View {
    @EnvironmentObject private var session: SessionManager
    let tool: WorkspaceSideTool
    @Binding var selection: WorkspaceSideTool?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Beside chat", selection: Binding(get: { tool }, set: { selection = $0 })) {
                    if session.capabilities.contains("terminal.list") {
                        Text("Terminal").tag(WorkspaceSideTool.terminal)
                    }
                    if session.capabilities.contains("project.files") {
                        Text("Files").tag(WorkspaceSideTool.files)
                    }
                }.pickerStyle(.segmented)
                Button { selection = nil } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }
                    .accessibilityLabel("Close side panel")
            }.padding(.horizontal, 8)
            Divider()
            if tool == .terminal {
                NativeTerminalScreen(closePanel: { selection = nil })
            } else {
                NavigationStack { ProjectFileBrowser() }
                    .task { await session.loadProjectContext(page: .files) }
            }
        }
    }
}

struct PromptMark: Identifiable, Equatable {
    let id: Int
    let title: String

    static func marks(_ entries: [String], startingAt first: Int) -> [Self] {
        entries.enumerated().compactMap { offset, entry in
            guard entry.hasPrefix("## User\n\n") || entry.hasPrefix("## User (checkpoint)\n\n") else { return nil }
            let text = NativeEntryPresentation(String(entry.prefix(512)), index: first + offset).body
            return Self(id: first + offset, title: text.isEmpty ? "Attachment" : String(text.prefix(90)))
        }
    }
}

struct PromptMap: View {
    let prompts: [PromptMark]
    let jump: (Int) -> Void
    @State private var showing = false
    @State private var selected: Int?

    var body: some View {
        if prompts.count > 1 {
            Button { showing = true } label: {
                VStack(spacing: 4) {
                    ForEach(prompts.suffix(14)) { item in
                        Capsule().fill(item.id == selected ? ZLTheme.focus : ZLTheme.muted)
                            .frame(width: item.id == selected ? 16 : 9, height: 2)
                    }
                    Text("\(prompts.count)").font(.caption2.monospacedDigit())
                }.frame(minWidth: 36, minHeight: 44).padding(.vertical, 8)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
            .accessibilityLabel("Jump to prompt").accessibilityIdentifier("prompt-map")
            .popover(isPresented: $showing) {
                NavigationStack {
                    List(prompts.reversed()) { item in
                        Button {
                            selected = item.id
                            showing = false
                            jump(item.id)
                        } label: {
                            VStack(alignment: .leading) {
                                Text("Message \(item.id + 1)").font(.caption).foregroundStyle(.secondary)
                                Text(item.title).lineLimit(2)
                            }
                        }
                    }
                    .navigationTitle("Loaded prompts").navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("Close") { showing = false } }
                }.frame(minWidth: 280, minHeight: 300).presentationDetents([.medium, .large])
            }
        }
    }
}

struct ReviewComment: Identifiable {
    let id = UUID()
    let file: String
    let line: ReviewLine
    let scope: [String]
    let revision: String?

    func appending(_ note: String, to draft: String) -> String? {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 2000 else { return nil }
        let quote = String(line.text.prefix(300))
        let body = "Review \(file) · diff line \(line.id)\n> \(quote)\n\(trimmed)"
        let result = draft.isEmpty ? body : draft + "\n\n" + body
        guard PendingSend.promptBytes(result) <= PendingSend.maximumPromptBytes else { return nil }
        return result
    }
}

struct ReviewCommentEditor: View {
    @EnvironmentObject private var session: SessionManager
    @Environment(\.dismiss) private var dismiss
    let comment: ReviewComment
    @State private var note = ""

    private var valid: Bool {
        session.operationScope == comment.scope && session.changesRevision == comment.revision &&
            session.selectedThreadID != nil && session.draftSaveIssue == nil &&
            session.state == .live && !session.readOnly && !session.sending
    }
    var body: some View {
        NavigationStack {
            Form {
                Section(comment.file) {
                    Text("Diff line \(comment.line.id)").font(.caption)
                    Text(String(comment.line.text.prefix(300))).font(.body.monospaced())
                }
                Section {
                    TextField("Review comment", text: $note, axis: .vertical).lineLimit(3...8)
                } footer: {
                    Text(valid ? "Adds the quoted line and comment to your conversation draft. Review it before sending." : "Session or changes unavailable. Reopen the current diff.")
                }
            }
            .navigationTitle("Comment").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add to draft") {
                        guard valid, let next = comment.appending(note, to: session.draft) else { return }
                        session.draft = next
                        dismiss()
                    }.disabled(!valid || comment.appending(note, to: session.draft) == nil)
                }
            }
        }
    }
}
