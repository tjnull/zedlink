import SwiftUI

struct HomeTerminal: Identifiable {
    let terminal: NativeTerminal
    let scope: [String]
    let sample: String?
    var id: String { terminal.id }

    static func tail(_ text: String) -> String {
        text.suffix(2048).split(whereSeparator: { $0.isNewline }).suffix(3)
            .map { String($0.suffix(120)) }.joined(separator: "\n")
    }
}

struct TerminalShelf: View {
    @EnvironmentObject private var session: SessionManager
    @Environment(\.scenePhase) private var phase
    @State private var rows: [HomeTerminal] = []
    @State private var live = false
    @State private var opening = false
    @State private var presented = false
    @State private var issue = ""
    let search: String

    private var active: Bool {
        phase == .active && !session.readOnly && session.state == .live && !presented && !session.demoPreview
    }

    var body: some View {
        Section {
            if search.isEmpty { Toggle("Show live output", isOn: $live) }
            if !issue.isEmpty { Text(issue).font(.caption).foregroundStyle(ZLTheme.warning) }
            ForEach(rows) { row in
                Button {
                    opening = true
                    Task {
                        defer { opening = false }
                        if await session.openHomeTerminal(row) { presented = true }
                        else { issue = "Terminal unavailable. Choose a current terminal." }
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label(row.terminal.title, systemImage: "terminal").lineLimit(1)
                            Spacer()
                            if let task = row.terminal.taskState { Text(task).font(.caption) }
                            Image(systemName: "chevron.right").font(.caption)
                        }
                        if live, active, let sample = row.sample, !sample.isEmpty {
                            Text(verbatim: sample).font(.caption.monospaced()).lineLimit(3)
                                .foregroundStyle(.white).padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.black, in: RoundedRectangle(cornerRadius: 8))
                                .privacySensitive()
                        }
                    }
                }.disabled(opening || !active || row.scope != session.operationScope)
            }
        } header: { Text("Workspace terminals") }
        footer: {
            if live { Text("Three most recent lines from up to three matches. Output can include secrets.") }
        }
        .fullScreenCover(isPresented: $presented) { NativeTerminalScreen() }
        .onChange(of: phase) { _, next in if next != .active { live = false; rows = [] } }
        .task(id: session.operationScope + [search, String(live), String(active)]) {
            rows = []; issue = ""
            guard active else { return }
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            while !Task.isCancelled {
                do {
                    let updated = try await session.homeTerminals(lines: live, query: search)
                    try Task.checkCancellation()
                    rows = updated
                    issue = ""
                } catch {
                    if Task.isCancelled { return }
                    rows = []; issue = "Couldn’t refresh terminals."
                }
                do { try await Task.sleep(for: .seconds(live ? 5 : 15)) } catch { return }
            }
        }
    }
}

struct UsagePanel: View {
    @EnvironmentObject private var session: SessionManager
    @Environment(\.scenePhase) private var phase
    @State private var settings: NativeThreadSettings?
    @State private var issue = false

    var body: some View {
        List {
            Section {
                if let settings {
                    Text(settings.modelName ?? session.snapshot?.title ?? "Current conversation")
                        .font(.headline)
                    if let provider = settings.benchmarkProvider {
                        Label(provider, systemImage: "cpu").foregroundStyle(.secondary)
                    }
                    if let used = settings.usedTokens, used >= 0, let limit = settings.maxTokens, limit > 0 {
                        let fraction = min(Double(used) / Double(limit), 1)
                        HStack(spacing: 18) {
                            ZStack {
                                Circle().stroke(Color.secondary.opacity(0.2), lineWidth: 7)
                                Circle().trim(from: 0, to: CGFloat(fraction))
                                    .stroke(fraction >= 0.85 ? ZLTheme.warning : ZLTheme.focus,
                                            style: StrokeStyle(lineWidth: 7, lineCap: .round))
                                    .rotationEffect(.degrees(-90))
                                Text(fraction, format: .percent.precision(.fractionLength(0))).font(.headline.monospacedDigit())
                            }.frame(width: 78, height: 78).padding(4)
                            VStack(alignment: .leading) {
                                Text("\(used.formatted()) / \(limit.formatted())").bold()
                                Text("\(max(limit - used, 0).formatted()) tokens left").foregroundStyle(.secondary)
                            }.font(.subheadline)
                        }.accessibilityElement(children: .combine)
                    } else { Text("Zed hasn’t reported the context limit.") }
                    if let input = settings.inputTokens { LabeledContent("Input tokens", value: input.formatted()) }
                    if let output = settings.outputTokens { LabeledContent("Output tokens", value: output.formatted()) }
                } else {
                    Text(issue ? "Usage unavailable from this agent." : "Reading agent usage…")
                }
            } header: { Text("Conversation context") }
            footer: { Text("Context counts apply to this conversation. Provider limits appear separately when the gateway has a recent report.") }
            if let limits = session.hardwareSample?.providerLimits {
                let current = limits.filter { $0.matches(settings?.benchmarkProvider, at: Int(Date().timeIntervalSince1970)) }
                if !current.isEmpty {
                    Section("Provider limits") {
                        ForEach(current.indices, id: \.self) { index in
                            let row = current[index]
                            VStack(alignment: .leading, spacing: 6) {
                                Text("\(row.remaining.formatted()) of \(row.limit.formatted()) \(row.unit) left")
                                ProgressView(value: Double(row.remaining), total: Double(row.limit))
                                Text("Resets \(Date(timeIntervalSince1970: Double(row.reset)), style: .relative)")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            BenchmarkHardwarePanel()
        }
        .navigationTitle("Usage").navigationBarTitleDisplayMode(.inline)
        .task(id: session.operationScope + [String(phase == .active), String(session.state == .live)]) {
            settings = nil; issue = false
            guard phase == .active, session.state == .live else { issue = true; return }
            while !Task.isCancelled {
                let response = try? await session.homeUsage()
                guard !Task.isCancelled else { return }
                settings = response
                issue = response == nil
                do { try await Task.sleep(for: .seconds(12)) } catch { return }
            }
        }
        .task(id: session.operationScope + [String(phase == .active), String(session.benchmarkRun != nil), String(session.state == .live)]) {
            if phase == .active && session.benchmarkRun == nil { await session.sampleHardware() }
        }
    }
}

// An explicit list of destinations, never a background dispatcher. Each destination
// is reconciled against its gateway before the user can review a new draft there.
@MainActor final class AgentPlan: ObservableObject {
    @Published var message = ""
    @Published var destinations: [MachineSession] = []
    func toggle(_ row: MachineSession) {
        if destinations.contains(where: { $0.id == row.id }) { destinations.removeAll { $0.id == row.id } }
        else if destinations.count < 8 { destinations.append(row) }
    }
    func clear() {
        destinations.removeAll()
        message = ""
    }
    static func canDraft(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && !trimmed.hasPrefix("/") && PendingSend.promptBytes(text) <= PendingSend.maximumPromptBytes
    }
}

struct AgentPlanView: View {
    @EnvironmentObject private var session: SessionManager
    @EnvironmentObject private var profiles: ProfileStore
    @EnvironmentObject private var library: SessionLibrary
    @ObservedObject var plan: AgentPlan
    @State private var opening = false
    @State private var issue = ""
    @State private var review: MachineSession?
    @State private var preparing: Task<Void, Never>?
    let rows: [MachineSession]

    private func available(_ row: MachineSession) -> Bool {
        guard rows.contains(where: { $0.id == row.id && $0.profile == row.profile }),
              !library.archived.contains(row.key), !library.removed.contains(row.key) else { return false }
        return session.profile == row.profile || profiles.monitoredRoutes.contains(row.profile)
    }

    var body: some View {
        List {
            Section {
                TextField("Instructions for the team", text: $plan.message, axis: .vertical)
                    .lineLimit(3...8)
                if !issue.isEmpty { Text(issue).foregroundStyle(ZLTheme.warning) }
            } header: { Text("Shared instructions") }
            footer: { Text("Choose up to eight exposed sessions. Open one draft at a time, customize and send it yourself. Unfinished plans stay in memory.") }
            if !plan.destinations.isEmpty {
                Section("Prepare drafts") {
                    ForEach(plan.destinations) { row in
                        Button {
                            review = row
                        } label: {
                            Label(row.thread.title, systemImage: "square.and.pencil")
                            Text(row.profile.name + " · " + row.target.label).font(.caption)
                        }.disabled(!available(row) || !AgentPlan.canDraft(plan.message))
                    }
                    Button("Clear plan", role: .destructive) { plan.clear() }
                }
            }
            Section("Shared agents") {
                ForEach(rows) { row in
                    let selected = plan.destinations.contains { $0.id == row.id }
                    Button { plan.toggle(row) } label: {
                        VStack(alignment: .leading) {
                            Label(row.thread.title, systemImage: selected ? "checkmark.square.fill" : "square")
                            Text(row.profile.name + " · " + row.target.label + " · " + row.thread.agentName)
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }.disabled(!selected && plan.destinations.count >= 8)
                }
            }
        }
        .disabled(opening)
        .onDisappear { preparing?.cancel() }
        .navigationTitle("Coordinate agents").navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Prepare a draft?", isPresented: Binding(get: { review != nil },
            set: { if !$0 { review = nil } }), titleVisibility: .visible, presenting: review) { row in
            Button("Open draft") { prepare(row) }
        } message: { row in
            Text(row.profile.name + " / " + row.target.label + " / " + row.thread.title)
        }
    }

    private func prepare(_ row: MachineSession) {
        guard available(row), !opening, AgentPlan.canDraft(plan.message) else { return }
        opening = true
        let text = plan.message
        preparing = Task {
            defer { opening = false }
            guard !Task.isCancelled, await session.openMachine(row, navigate: false), !Task.isCancelled,
                  available(row), session.capabilities.contains("thread.send"),
                  session.profile == row.profile, session.pending == nil, !session.readOnly, !session.sending,
                  session.draftSaveIssue == nil, session.draft.isEmpty,
                  session.attachments.isEmpty, session.contextPaths.isEmpty,
                  plan.message == text, plan.destinations.contains(where: { $0.id == row.id })
            else {
                issue = "No draft added. Check permissions, connection and existing drafts."
                return
            }
            session.draft = text
            plan.toggle(row)
            if plan.destinations.isEmpty { plan.clear() }
            profiles.markUsed(row.profile)
            session.notificationThreadID = row.thread.id
        }
    }
}
