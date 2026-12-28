import SwiftUI

enum BenchmarkKind: String, CaseIterable, Identifiable {
    case model = "Model", harness = "Harness", skill = "Skill", team = "Multi-agent"
    var id: String { rawValue }

    static func validSkill(_ value: String) -> Bool {
        (1...64).contains(value.utf8.count) && value.allSatisfy {
            $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0))
        } && !value.hasPrefix(".")
    }

    func instructions(skill: String) -> String {
        let task: String
        switch self {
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

    var prompt: String { "ZedLink benchmark \(id.uuidString)\n" + kind.instructions(skill: skill) }
    var setup: String {
        [model, harness, configuration?.effortName, configuration?.profileID, kind == .skill ? skill : nil]
            .compactMap { $0 }.joined(separator: " · ")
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
    var tools = 0
    var children = 0
    var outcome = "Waiting for desktop confirmation"
    var passed = false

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
        guard answer == "102,104" else { finish("Answer did not match", now: now); return }
        let names = calls.compactMap { $0.toolName?.lowercased() }
        let verified: Bool
        switch plan.kind {
        case .model: verified = tools == 0 && children == 0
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
        duration = max(0, now - start)
    }
}

extension SessionManager {
    var benchmarkBlocker: String? {
        guard state == .live, !demoPreview, !readOnly else { return "Connect with control access to a live desktop." }
        guard let snapshot, snapshot.threadID == selectedThreadID else { return "Open a shared session first." }
        guard canSend, pending == nil else { return "Review delivery and send access in Sessions." }
        guard snapshot.status == "Idle", !snapshot.isBusy, snapshot.pendingApprovals.isEmpty,
              elicitations.isEmpty, queuedMessages.isEmpty else { return "Wait for the session and queue to finish." }
        guard draft.isEmpty, attachments.isEmpty, contextPaths.isEmpty else { return "Finish the current draft in Sessions first." }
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
    @State private var approved: BenchmarkPlan?
    @State private var settings = false
    @State private var reviewing = false
    let openSession: () -> Void

    var body: some View {
        let plan = session.benchmarkPlan(kind, skill: skill)
        List {
            Section {
                VStack(alignment: .leading, spacing: 9) {
                    Label(plan.title, systemImage: "desktopcomputer").font(.headline)
                    Text(plan.setup).font(.subheadline).foregroundStyle(ZLTheme.focus)
                    if let host = session.desktopDescription { Text(host).font(.caption).foregroundStyle(ZLTheme.muted) }
                    if session.threadSettings != nil {
                        Button("Agent settings", systemImage: "slider.horizontal.3") { settings = true }
                            .buttonStyle(.borderless).disabled(session.benchmarkRun != nil)
                    }
                    Button("Open Sessions", action: openSession).buttonStyle(.borderless)
                }.padding(.vertical, 4)
            } header: { Text("Desktop session") }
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
                    if kind == .skill {
                        TextField("Installed skill name", text: $skill).textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                    Text(kind.instructions(skill: skill.isEmpty ? "selected" : skill)).font(.subheadline)
                    Text("One real message in this session. Use a disposable project and confirm the model is local on your desktop. Approvals and network latency count toward elapsed time.")
                        .font(.footnote).foregroundStyle(ZLTheme.muted)
                    if let blocker = session.benchmarkBlocker { Text(blocker).font(.footnote).foregroundStyle(ZLTheme.warning) }
                    Button("Review benchmark", systemImage: "play.fill") { approved = plan }
                        .buttonStyle(ZLPrimaryButtonStyle())
                        .disabled(reviewing || session.benchmarkBlocker != nil || (kind == .skill && !BenchmarkKind.validSkill(skill)))
                }
            }
            if !session.benchmarkIssue.isEmpty { Text(session.benchmarkIssue).foregroundStyle(ZLTheme.warning) }
            Section("Compare · \(kind.rawValue)") {
                let runs = session.benchmarkResults.filter { $0.plan.kind == kind }
                if runs.isEmpty {
                    Text("Results appear here after a run. Switch models in Agent settings to compare the same task.")
                        .font(.footnote).foregroundStyle(ZLTheme.muted)
                } else {
                    let longest = max(0.001, runs.compactMap(\.duration).max() ?? 0)
                    ForEach(runs) { run in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(run.plan.setup).font(.subheadline.bold())
                            Text(run.outcome).font(.caption.weight(.medium)).foregroundStyle(run.passed ? ZLTheme.healthy : ZLTheme.warning)
                            ProgressView(value: run.duration ?? 0, total: longest).tint(run.passed ? ZLTheme.healthy : ZLTheme.muted)
                            Text("Total \(seconds(run.duration)) · First reply \(seconds(run.firstReply))")
                            Text("\(run.tools) tool calls · \(run.children) new agents")
                        }.font(.caption.monospacedDigit()).padding(.vertical, 5)
                    }
                    Text("Bars compare elapsed time. First reply measures the first observed answer. Evidence comes from visible Zed entries. Results stay in memory for this session.")
                        .font(.caption).foregroundStyle(ZLTheme.muted)
                    Button("Clear results", role: .destructive) { session.clearBenchmarks() }
                }
            }
        }
        .zlGroupedList()
        .sheet(isPresented: $settings) { SessionModelControls() }
        .confirmationDialog("Run with the desktop’s current model?", isPresented: Binding(
            get: { approved != nil }, set: { if !$0 { approved = nil } }
        ), titleVisibility: .visible, presenting: approved) { reviewed in
            Button("I verified the local setup · Run once") {
                reviewing = true
                Task { await session.startBenchmark(reviewed); reviewing = false }
            }
        } message: { reviewed in
            Text("\(reviewed.title)\n\(reviewed.setup)\n\n\(reviewed.prompt)")
        }
        .onChange(of: session.operationScope) { _, _ in approved = nil; settings = false }
    }

    private func seconds(_ value: TimeInterval?) -> String {
        value.map { String(format: "%.2f s", $0) } ?? "—"
    }
}
