import SwiftUI
import UniformTypeIdentifiers

struct SharedItemsView: View {
    @EnvironmentObject private var session: SessionManager
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [SharedDraft] = []
    @State private var issue = ""
    @State private var scope: [String] = []
    @State private var imported = Set<UUID>()
    @State private var importing = false
    @State private var reading = false
    let canImport: Bool

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if !issue.isEmpty { Text(issue).foregroundStyle(ZLTheme.warning) }
                    if entries.isEmpty && issue.isEmpty {
                        ContentUnavailableView("No shared items", systemImage: "square.and.arrow.down",
                            description: Text("Choose ZedLink in the iOS Share Sheet to save a link, text, a photo or a PDF or text file excerpt."))
                    }
                    ForEach(entries) { item in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(item.created, style: .relative).font(.caption).foregroundStyle(.secondary)
                            if let destination = item.destination {
                                Label("Intended for " + destination, systemImage: "person.crop.circle")
                                    .foregroundStyle(ZLTheme.focus)
                            }
                            if let data = item.jpeg, let image = UIImage(data: data) {
                                Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 180)
                                    .accessibilityLabel("Shared image")
                            }
                            if !item.text.isEmpty { Text(verbatim: item.text).textSelection(.enabled) }
                            HStack {
                                if canImport {
                                    Button("Add to draft", systemImage: "plus") { add(item) }
                                        .disabled(imported.contains(item.id) || session.sending || session.state != .live || session.readOnly)
                                }
                                Spacer()
                                Button("Delete", role: .destructive) { remove(item) }
                            }.buttonStyle(.borderless).frame(minHeight: 44)
                        }
                    }
                } header: {
                    if canImport { Text(session.snapshot?.title ?? "Current conversation") }
                } footer: {
                    Text("Items are local to this device. Unused items are removed on the next inbox check after 24 hours. Adding one to a draft does not send it.")
                }
            }
            .navigationTitle("Shared items")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Import file", systemImage: "doc.badge.plus") { importing = true }
                        .disabled(reading).accessibilityIdentifier("import-document")
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
                guard let url = try? result.get() else { return }
                reading = true
                Task {
                    defer { reading = false }
                    let item = await Task.detached(priority: .userInitiated) { SharedDocument.read(url) }.value
                    guard let item else { issue = ShareInbox.Failure.invalid.localizedDescription; return }
                    do { try ShareInbox().save(item); reload() }
                    catch { issue = error.localizedDescription }
                }
            }
            .overlay { if reading { ProgressView("Reading file…").padding().background(.regularMaterial) } }
            .onAppear { scope = session.operationScope; reload() }
            .refreshable { reload() }
            .onChange(of: session.operationScope) { _, _ in if canImport { dismiss() } }
        }
    }

    private func reload() {
        do { entries = try ShareInbox().items(); issue = "" }
        catch { issue = error.localizedDescription }
    }

    private func remove(_ item: SharedDraft) {
        do { try ShareInbox().remove(item.id); reload() }
        catch { issue = "Couldn’t remove this item. Pull down to refresh." }
    }

    private func add(_ item: SharedDraft) {
        guard scope == session.operationScope, session.selectedThreadID != nil,
              session.snapshot?.threadID == session.selectedThreadID,
              session.state == .live, !session.readOnly, !session.sending,
              !imported.contains(item.id), item.valid else { return }
        do {
            let inbox = try ShareInbox()
            guard try inbox.items().contains(item) else { reload(); return }
            if let jpeg = item.jpeg {
                guard UIImage(data: jpeg) != nil else { issue = "Can’t open this image."; return }
                if let problem = session.attachImage(jpeg, replacing: nil, scope: scope) { issue = problem; return }
            } else {
                let value = session.draft.isEmpty ? item.text : session.draft + "\n" + item.text
                guard PendingSend.promptBytes(value) <= PendingSend.maximumPromptBytes else {
                    issue = "Shorten your existing draft first. The combined message exceeds the send limit."
                    return
                }
                guard !value.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/") else {
                    issue = "Finish your slash command before importing text."
                    return
                }
                session.draft = value
                if let warning = session.draftSaveIssue {
                    imported.insert(item.id)
                    issue = warning
                    return
                }
            }
            imported.insert(item.id)
            try inbox.remove(item.id)
            dismiss()
        } catch { issue = imported.contains(item.id) ? "Draft updated. Delete the shared copy manually." : error.localizedDescription }
    }
}
