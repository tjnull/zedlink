import SwiftUI

extension NativeThreadSettings {
    var benchmarkSelector: ModelSelector? {
        guard !external else { return nil }
        return selectors.first { $0.category == .model && $0.id == "native-model" }
    }

    var benchmarkProvider: String? {
        guard let selector = benchmarkSelector else { return nil }
        return selector.choices.first { $0.id == selector.current }?.group
    }
}

struct BenchmarkSetupPicker: View {
    @EnvironmentObject private var session: SessionManager
    @EnvironmentObject private var library: SessionLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var catalog: ModelSelector?
    @State private var choice: ModelSelector.Choice?
    @State private var query = ""
    @State private var browsingModels = true
    @State private var loading = true
    @State private var applying = false
    @State private var error = ""
    @State private var confirming: NativeThread?
    @State private var creating = false

    private var shared: [NativeThread] {
        guard session.state == .live, let profile = session.profile, let target = session.targetID else { return [] }
        return session.threads.filter { thread in
            let key = SessionLibrary.key(profile: profile.gatewayID, target: target, thread: thread.id)
            return !library.archived.contains(key) && !library.removed.contains(key)
        }
    }
    private var native: [NativeThread] { shared.filter { !$0.isExternalACP } }
    private var canCreate: Bool {
        !session.demoPreview && session.capabilities.contains("thread.create") &&
            session.createAgents.contains { $0.kind == "zed" }
    }
    private var workspace: String {
        session.targets.first { $0.id == session.targetID }?.displayName(in: session.targets) ?? "Workspace"
    }

    // Selecting a thread is part of setup. Only a workspace change should close the sheet.
    private var workspaceScope: [String] { Array(session.operationScope.dropLast()) }

    var body: some View {
        NavigationStack { setupDialogs }
            .interactiveDismissDisabled(applying)
            .task { await load() }
            .onChange(of: workspaceScope) { _, _ in dismiss() }
    }

    @ViewBuilder private var browseHeader: some View {
        if let choice {
            Section {
                LabeledContent(choice.group ?? "Provider", value: choice.name)
                Button("Change model") { self.choice = nil; error = "" }
            } header: { Text("Choose a Zed Agent session") }
            footer: { Text("Changing a model affects this conversation on desktop too. You’ll review the test separately.") }
        } else {
            Picker("Browse", selection: $browsingModels) {
                Text("Models").tag(true)
                Text("Sessions").tag(false)
            }.pickerStyle(.segmented)
        }
    }

    @ViewBuilder private var results: some View {
        if loading || applying {
            ProgressView(applying ? "Checking desktop setup…" : "Reading desktop models…")
        } else if browsingModels && choice == nil {
            models
        } else {
            sessions
        }
    }

    private var setupList: some View {
        List {
            browseHeader
            if session.demoPreview { Text("Demo · Sample data only").font(.footnote).foregroundStyle(.secondary) }
            if !error.isEmpty { Text(error).font(.footnote).foregroundStyle(ZLTheme.warning) }
            results
        }
        .zlGroupedList()
        .disabled(applying)
        .navigationTitle(workspace).navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Model, provider or session")
        .onChange(of: browsingModels) { _, _ in query = ""; error = "" }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }.disabled(applying)
            }
        }
    }

    private var confirmingModel: Binding<Bool> {
        Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } })
    }

    private var modelDialog: some View {
        setupList.confirmationDialog("Change the model in this conversation?", isPresented: confirmingModel,
                                     titleVisibility: .visible, presenting: confirming) { thread in
            Button("Use " + (choice?.name ?? "model")) { apply(thread) }
        } message: { thread in
            Text(verbatim: [thread.title, choice?.group, choice?.name].compactMap { $0 }.joined(separator: " · "))
        }
    }

    private var setupDialogs: some View {
        let title = "Create a shared Zed Agent session in " + workspace + "?"
        let action = choice.map { "Create with " + $0.name } ?? "Create session"
        return modelDialog.confirmationDialog(title, isPresented: $creating, titleVisibility: .visible) {
            Button(action) { apply(nil) }
        } message: { Text("Zed will open a new conversation for benchmarks. No prompt will be sent.") }
    }

    @ViewBuilder private var models: some View {
        let matches = catalog?.choices.filter { $0.matches(query) } ?? []
        let groups = Dictionary(grouping: matches) { $0.group ?? "Zed" }
        let preferred = matches.first { $0.id == catalog?.current }?.group
        let providers = groups.keys.sorted { left, right in
            if left == preferred { return right != preferred }
            return right != preferred && left < right
        }
        if native.isEmpty {
            Section("Zed Agent") {
                Text("Share a Zed Agent conversation in this workspace with /remote-control to see desktop models, including local providers.")
                if canCreate { createButton }
            }
        } else if catalog?.choices.isEmpty != false {
            Text("No models reported. Check the provider in Zed or choose a shared session.")
            Button("Reload models") { Task { await load() } }
        } else if matches.isEmpty {
            ContentUnavailableView.search(text: query)
        } else {
            if !session.capabilities.contains("thread.settings.update") && !session.demoPreview {
                Text("Model changes are disabled. Choose a session with the desired model already selected in Zed.").font(.footnote)
                Button("Browse sessions") { browsingModels = false }
            }
            ForEach(providers, id: \.self) { provider in
                Section(provider) {
                    ForEach(groups[provider] ?? []) { item in
                        Button {
                            choice = item
                            query = ""
                            error = ""
                        } label: {
                            HStack {
                                Label(item.name, systemImage: "cpu")
                                Spacer()
                                if session.threadSettings?.benchmarkSelector?.current == item.id {
                                    Image(systemName: "checkmark").accessibilityLabel("Selected")
                                }
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            }
                        }.accessibilityLabel(item.name)
                    }
                }
            }
        }
    }

    private var createButton: some View {
        Button("New Zed Agent session", systemImage: "plus") { creating = true }
    }

    @ViewBuilder private var sessions: some View {
        Section("Zed Agent") {
            if canCreate { createButton }
            if native.isEmpty { Text("No shared Zed Agent sessions in this workspace.").foregroundStyle(.secondary) }
            rows(native)
        }
        if choice == nil {
            Section("External agents") { rows(shared.filter(\.isExternalACP)) }
        }
    }

    private func rows(_ threads: [NativeThread]) -> some View {
        ForEach(threads.filter { query.isEmpty || ($0.title + " " + $0.agentName).localizedCaseInsensitiveContains(query) }) { thread in
            Button {
                if choice == nil { apply(thread) } else { confirming = thread }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(thread.title).font(.headline)
                    Text(thread.agentName + " · " + SessionActivity(thread).rawValue).font(.caption).foregroundStyle(.secondary)
                }
            }.accessibilityLabel(thread.title)
                .accessibilityValue(thread.agentName + " · " + SessionActivity(thread).rawValue)
                .disabled(thread.status != "Idle" || SessionActivity(thread).inProgress)
        }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        if session.capabilities.contains("thread.create") { await session.loadCreateOptions() }
        guard !Task.isCancelled else { return }
        guard let thread = native.first(where: { $0.id == session.selectedThreadID }) ?? native.first else { return }
        do { catalog = try await session.benchmarkCatalog(threadID: thread.id).benchmarkSelector }
        catch { catalog = nil }
    }

    private func apply(_ thread: NativeThread?) {
        guard !applying, session.canChooseBenchmarkSetup else { return }
        applying = true
        error = ""
        let scope = session.operationScope
        let requested = choice
        Task { @MainActor in
            defer { applying = false }
            guard scope == session.operationScope, session.canChooseBenchmarkSetup else { return }
            if let thread {
                guard shared.contains(where: { $0.id == thread.id && $0.status == "Idle" && !SessionActivity($0).inProgress && $0.isExternalACP == thread.isExternalACP })
                else { error = "This session changed. Choose another idle session."; return }
                await session.select(thread.id)
            } else {
                guard canCreate, let agent = session.createAgents.first(where: { $0.kind == "zed" }),
                      await session.createThread(title: "Benchmarks", agentID: agent.id)
                else { error = "Couldn’t confirm creation. Check Sessions before trying again."; return }
            }
            let selected = session.operationScope
            guard selected.dropLast() == scope.dropLast(), let id = session.selectedThreadID,
                  thread == nil || thread?.id == id, session.snapshot?.threadID == id
            else { error = "Couldn’t open this session. Refresh and try again."; return }
            await session.refreshSessionControls()
            guard selected == session.operationScope else { return }
            if let requested {
                guard session.canChooseBenchmarkSetup, session.controlsIssue.isEmpty,
                      let selector = session.threadSettings?.benchmarkSelector,
                      selector.choices.contains(requested) else {
                    error = "This model is unavailable for the selected session. Check the provider in Zed."
                    return
                }
                if selector.current != requested.id {
                    if let reason = session.settingsUnavailable ?? session.benchmarkSessionBlocker {
                        error = reason
                        return
                    }
                    await session.updateAgentSettings(selection: (selector, requested))
                    guard selected == session.operationScope,
                          session.threadSettings?.benchmarkSelector?.current == requested.id else {
                        error = "Zed didn’t confirm the model change. Check Agent settings."
                        return
                    }
                }
            }
            dismiss()
        }
    }
}
