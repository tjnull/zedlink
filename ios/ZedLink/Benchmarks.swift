import SwiftUI

enum BenchmarkKind: String, CaseIterable, Identifiable {
    case model = "Model", harness = "Harness", skill = "Skill", team = "Multi-agent", custom = "Custom"
    var id: String { rawValue }

    static func validSkill(_ value: String) -> Bool {
        (1...64).contains(value.utf8.count) && value.allSatisfy {
            $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0))
        } && !value.hasPrefix(".")
    }

    func instructions(skill: String) -> String {
        let task: String
        switch self {
        case .custom: return "Use no tools. Return only the exact answer with no explanation."
        case .model: task = "Use no tools. Compute 17 × 6 and 13 × 8."
        case .harness: task = "Use the directory listing tool once on the project root. Do not read file contents or include filenames. Then compute 17 × 6 and 13 × 8."
        case .skill: task = "Invoke the installed \(skill) skill once to check the calculations 17 × 6 and 13 × 8. If unavailable or unsuitable, reply UNAVAILABLE."
        case .team: task = "Delegate 17 × 6 and 13 × 8 to two distinct subagents, one calculation each. Wait for both replies. If you cannot delegate, reply UNAVAILABLE."
        }
        return "\(task) Do not edit files, run commands or use network tools. Return only the two results in order, separated by a comma with no spaces."
    }
}

struct BenchmarkPlan: Identifiable, Equatable {
    let id = UUID()
    let scope: [String]
    let kind: BenchmarkKind
    let skill: String
    let model: String
    let harness: String
    let configuration: NativeThreadSettings?
    let title: String

    var customTask = ""
    var expected = ""
    var caseName = ""
    var valid: Bool {
        switch kind {
        case .skill: return BenchmarkKind.validSkill(skill)
        case .custom:
            return [caseName, customTask, expected].allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                && caseName.utf8.count <= 48 && customTask.utf8.count <= 4096 && expected.utf8.count <= 512
        default: return true
        }
    }

    var prompt: String {
        "ZedLink benchmark \(id.uuidString)\n" + kind.instructions(skill: skill) + (kind == .custom ? "\n" + customTask : "")
    }
    var setup: String {
        [model, configuration?.benchmarkProvider, harness, configuration?.effortName, configuration?.profileID, kind == .skill ? skill : nil, kind == .custom ? caseName : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }

    func matchesReviewedSetup(_ reviewed: Self) -> Bool {
        scope == reviewed.scope && kind == reviewed.kind && setup == reviewed.setup &&
            title == reviewed.title && configuration?.external == reviewed.configuration?.external &&
            configuration?.thinkingEnabled == reviewed.configuration?.thinkingEnabled &&
            configuration?.selectors.map(\.current) == reviewed.configuration?.selectors.map(\.current)
    }
}

struct BenchmarkRun: Identifiable {
    let plan: BenchmarkPlan
    let start: TimeInterval
    let firstEntry: Int
    let previousChildren: Set<String>
    var id: UUID { plan.id }
    var accepted = false
    var firstReply: TimeInterval?
    var duration: TimeInterval?
    var completedAt: Date?
    var tools = 0
    var children = 0
    var outcome = "Waiting for desktop confirmation"
    var passed = false
    var hardware = BenchmarkHardware()

    mutating func observe(_ snapshot: ThreadSnapshot, now: TimeInterval) {
        guard accepted, duration == nil else { return }
        let rows = snapshot.entries.enumerated().compactMap { offset, text -> NativeEntryPresentation? in
            let index = snapshot.entryStartIndex + offset
            return index < firstEntry ? nil : NativeEntryPresentation(text, index: index)
        }
        guard let index = rows.firstIndex(where: { $0.kind == .user && $0.body == plan.prompt }) else {
            if snapshot.entryStartIndex > firstEntry { finish("Incomplete history", now: now) }
            return
        }
        let turn = rows.dropFirst(index + 1)
        guard index == 0, !turn.contains(where: { $0.kind == .user }) else {
            finish("Overlapping turns · Inconclusive", now: now)
            return
        }
        let calls = turn.filter { $0.kind == .tool }
        tools = calls.count
        children = snapshot.subagents.filter { !previousChildren.contains($0.id) }.count
        let answer = turn.last(where: { $0.kind == .assistant && !$0.body.isEmpty })?.body
        if answer != nil && firstReply == nil { firstReply = max(0, now - start) }
        if !snapshot.pendingApprovals.isEmpty { outcome = "Needs approval in Sessions"; return }
        guard !snapshot.isBusy, snapshot.status == "Idle" else { outcome = "Running in Zed"; return }
        guard snapshot.agentError == nil else { finish("Agent reported an error", now: now); return }
        guard let answer else { finish("No answer observed", now: now); return }
        guard answer == (plan.kind == .custom ? plan.expected.trimmingCharacters(in: .whitespacesAndNewlines) : "102,104") else { finish("Answer did not match", now: now); return }
        let names = calls.compactMap { $0.toolName?.lowercased() }
        let verified: Bool
        switch plan.kind {
        case .model, .custom: verified = tools == 0 && children == 0
        case .harness: verified = tools == 1 && names.contains { $0.contains("list_directory") || $0.contains("list directory") }
        case .skill: verified = names.contains { $0.contains(plan.skill.lowercased()) && $0.contains("skill") }
        case .team:
            let finished = snapshot.subagents.filter {
                !previousChildren.contains($0.id) && ["completed", "done", "finished"].contains($0.status.lowercased())
            }
            verified = finished.count >= 2
        }
        let failed = calls.contains { call in
            let offset = call.id - snapshot.entryStartIndex
            return (snapshot.entryMeta.indices.contains(offset) && snapshot.entryMeta[offset]?.toolFailed == true)
                || call.toolStatus?.lowercased().contains("fail") == true
        }
        passed = verified && !failed
        finish(failed ? "Tool failed" : verified ? "Passed" : "Answer matched · Setup unverified", now: now)
    }

    mutating func finish(_ label: String, now: TimeInterval) {
        outcome = label
        completedAt = Date()
        duration = max(0, now - start)
    }
}

extension SessionManager {
    var benchmarkArchive: BenchmarkArchive? {
        guard !demoPreview, let profile, let targetID else { return nil }
        return BenchmarkArchive(name: "zedlink.benchmarks.\(profile.id.uuidString).\(targetID)")
    }

    var benchmarkBlocker: String? {
        if let reason = benchmarkSessionBlocker { return reason }
        guard let settings = threadSettings else { return "Refresh Agent settings." }
        if !settings.external && settings.benchmarkProvider == nil { return "Choose a model available in Zed." }
        return nil
    }

    var benchmarkSessionBlocker: String? {
        guard state == .live, !demoPreview, !readOnly else { return "Connect with control access to a live desktop." }
        guard let snapshot, snapshot.threadID == selectedThreadID else { return "Choose a model or shared session first." }
        guard controlsIssue.isEmpty else { return "Refresh the model and session controls in Agent settings." }
        guard canSend, pending == nil else { return "Review delivery and send access in Sessions." }
        guard snapshot.status == "Idle", !snapshot.isBusy, snapshot.pendingApprovals.isEmpty,
              elicitations.isEmpty, queuedMessages.isEmpty else { return "Wait for the session and queue to finish." }
        guard draft.isEmpty, draftSaveIssue == nil, attachments.isEmpty, contextPaths.isEmpty else { return "Finish the current draft in Sessions first." }
        return nil
    }

    func benchmarkPlan(_ kind: BenchmarkKind, skill: String) -> BenchmarkPlan {
        let agent = threads.first { $0.id == selectedThreadID }?.agentName ?? "Unknown agent"
        return BenchmarkPlan(scope: operationScope, kind: kind, skill: skill,
            model: threadSettings?.modelName ?? "Model not reported", harness: agent,
            configuration: threadSettings, title: snapshot?.title ?? "No session selected")
    }
}

struct BenchmarkView: View {
    @EnvironmentObject private var session: SessionManager
    @State private var kind: BenchmarkKind = .model
    @State private var skill = ""
    @State private var taskText = ""
    @State private var expected = ""
    @State private var caseName = ""
    @State private var approved: BenchmarkPlan?
    @State private var settings = false
    @State private var choosing = false
    @State private var reviewing = false
    let openSession: () -> Void

    private var reviewedPlan: BenchmarkPlan {
        var plan = session.benchmarkPlan(kind, skill: skill)
        if kind == .custom {
            plan.caseName = caseName
            plan.customTask = taskText
            plan.expected = expected
        }
        return plan
    }

    var body: some View {
        let plan = reviewedPlan
        List {
            setupSection(plan)
            if let run = session.benchmarkRun {
                Section("Measuring · \(run.plan.kind.rawValue)") {
                    Text(run.outcome)
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        MetricStrip(values: [
                            ("Seconds", Int(max(0, ProcessInfo.processInfo.systemUptime - run.start)), ZLTheme.focus),
                            ("Tools", run.tools, ZLTheme.healthy), ("New agents", run.children, ZLTheme.warning)
                        ])
                    }
                    if session.pending != nil { Text(session.delivery).font(.footnote) }
                    Button("End measurement") { session.endBenchmark() }
                    Text("Ending measurement leaves the agent running. Use Sessions to approve or stop the turn.").font(.caption)
                }
            } else {
                Section("Test") {
                    Picker("Benchmark", selection: $kind) {
                        ForEach(BenchmarkKind.allCases) { item in Text(item.rawValue).tag(item) }
                    }
                    if kind == .custom {
                        TextField("Case name", text: $caseName)
                        TextField("Task to send", text: $taskText, axis: .vertical).lineLimit(2...6)
                        TextField("Expected answer · checked locally", text: $expected, axis: .vertical)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        Text("Use a unique name per test. The case name appears in exports. Only the task goes to Zed.")
                            .font(.caption).foregroundStyle(ZLTheme.muted)
                    }
                    if kind == .skill {
                        TextField("Installed skill name", text: $skill).textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                    Text(kind.instructions(skill: skill.isEmpty ? "selected" : skill)).font(.subheadline)
                    Text("One real message in this session. Use a disposable project and verify the provider in Zed. External providers can incur charges. Approvals and network latency count toward elapsed time.")
                        .font(.footnote).foregroundStyle(ZLTheme.muted)
                    if let blocker = session.benchmarkBlocker { Text(blocker).font(.footnote).foregroundStyle(ZLTheme.warning) }
                    Button("Review benchmark", systemImage: "play.fill") { approved = plan }
                        .buttonStyle(ZLPrimaryButtonStyle())
                        .disabled(reviewing || session.benchmarkBlocker != nil || !plan.valid)
                }
            }
            if !session.benchmarkIssue.isEmpty { Text(session.benchmarkIssue).foregroundStyle(ZLTheme.warning) }
            if !session.demoPreview, session.state == .live { BenchmarkHardwarePanel() }
            if let archive = session.benchmarkArchive {
                BenchmarkHistory(archive: archive, kind: kind, recent: session.benchmarkResults)
                    .id(archive.name)
            }
            comparison
        }
        .zlGroupedList()
        .sheet(isPresented: $choosing) { BenchmarkSetupPicker() }
        .refreshable { await session.refreshSessionControls() }
        .sheet(isPresented: $settings) { SessionModelControls() }
        .confirmationDialog("Run with the desktop’s current model?", isPresented: Binding(
            get: { approved != nil }, set: { if !$0 { approved = nil } }
        ), titleVisibility: .visible, presenting: approved) { reviewed in
            Button("I verified this setup · Run once") {
                reviewing = true
                Task { await session.startBenchmark(reviewed); reviewing = false }
            }
        } message: { reviewed in
            Text("\(reviewed.title)\n\(reviewed.setup)\n\n\(reviewed.prompt)")
        }
        .onChange(of: session.operationScope) { _, _ in approved = nil; settings = false; taskText = ""; expected = ""; caseName = "" }
    }

    private func setupSection(_ plan: BenchmarkPlan) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 9) {
                if session.selectedThreadID != nil {
                    Text(plan.model).font(.title3.weight(.semibold))
                    Text([plan.configuration?.benchmarkProvider, plan.harness, plan.configuration?.effortName, plan.configuration?.profileID]
                        .compactMap { $0 }.joined(separator: " · ")).font(.subheadline).foregroundStyle(ZLTheme.focus)
                    Label(plan.title, systemImage: "bubble.left").font(.subheadline).lineLimit(2)
                } else {
                    Label("Choose a benchmark setup", systemImage: "cpu").font(.headline)
                }
                if let host = session.desktopDescription { Text(host).font(.caption).foregroundStyle(ZLTheme.muted) }
                if session.threadSettings?.external != false {
                    Text("For local models, choose a shared Zed Agent session or create one here.")
                        .font(.footnote).foregroundStyle(ZLTheme.muted)
                }
                Button("Choose setup", systemImage: "cpu") { choosing = true }
                    .buttonStyle(.borderless).disabled(!session.canChooseBenchmarkSetup || reviewing)
                    .accessibilityIdentifier("benchmark-setup")
                if let configuration = session.threadSettings, let used = configuration.usedTokens,
                   let total = configuration.maxTokens, total > 0, used >= 0 {
                    ProgressView(value: Double(min(used, total)), total: Double(total)) {
                        Text("Context · \(used) of \(total) tokens").font(.caption.monospacedDigit())
                    }.tint(Double(used) / Double(total) > 0.85 ? ZLTheme.warning : ZLTheme.focus)
                }
                if session.selectedThreadID != nil {
                    Button("Agent settings", systemImage: "slider.horizontal.3") { settings = true }
                        .buttonStyle(.borderless).disabled(session.benchmarkRun != nil)
                }
                Button(session.selectedThreadID == nil ? "Open Sessions" : "Open conversation", action: openSession).buttonStyle(.borderless)
            }.padding(.vertical, 4)
        } header: { Text("Desktop session") }
    }

    private var comparison: some View {
        Section("Compare · \(kind.rawValue)") {
            let runs = session.benchmarkResults.filter { $0.kind == kind.rawValue }
            if runs.isEmpty {
                Text("Results appear here after a run. Choose another setup to compare the same task across sessions.")
                    .font(.footnote).foregroundStyle(ZLTheme.muted)
            } else {
                let longest = max(0.001, runs.map(\.seconds).max() ?? 0)
                ForEach(runs) { run in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(run.setup).font(.subheadline.bold())
                        Text(run.outcome ?? (run.passed ? "Passed" : "Failed")).font(.caption.weight(.medium)).foregroundStyle(run.passed ? ZLTheme.healthy : ZLTheme.warning)
                        ProgressView(value: run.seconds, total: longest).tint(run.passed ? ZLTheme.healthy : ZLTheme.muted)
                        Text("Total \(seconds(run.seconds)) · First reply \(seconds(run.firstReply))")
                        Text("\(run.tools) tool calls · \(run.agents) new agents")
                        if let hardware = run.hardware { Text(hardware.summary) }
                    }.font(.caption.monospacedDigit()).padding(.vertical, 5)
                }
                Text("Bars compare elapsed time. First reply measures the first observed answer. Evidence comes from visible Zed entries. The last 20 measurements stay here across sessions in this workspace until disconnect.")
                    .font(.caption).foregroundStyle(ZLTheme.muted)
                Button("Clear recent results", role: .destructive) { session.clearBenchmarks() }
            }
        }
    }

    private func seconds(_ value: TimeInterval?) -> String {
        value.map { String(format: "%.2f s", $0) } ?? "—"
    }
}
