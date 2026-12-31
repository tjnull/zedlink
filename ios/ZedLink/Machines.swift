import SwiftUI

struct MachineReport {
    var targets: [ZedTarget] = []
    var issue: String?
    var readOnly = false
    var checked = Date()
    var elapsedMS: Int?
    var resources = ""
    var wakeID: String?
    var wakeName: String?

    static func load(_ profile: ConnectionProfile) async -> MachineReport {
        guard let token = await CredentialVault.shared.read(profile) else {
            return MachineReport(issue: "Pair this device")
        }
        do {
            let client = GatewayClient(profile: profile, token: token)
            let started = ProcessInfo.processInfo.systemUptime
            let registry = try await client.rpc("instance.list", params: ["include_sessions": true])
            guard let rows = registry["targets"] as? [[String: Any]] else { throw GatewayFailure.invalidResponse }
            var report = MachineReport(targets: rows.compactMap(ZedTarget.parse), readOnly: registry["read_only"] as? Bool == true)
            report.elapsedMS = Int(((ProcessInfo.processInfo.systemUptime - started) * 1000).rounded())
            if let host = registry["host"] as? [String: Any] {
                var details: [String] = []
                if let memory = host["memory_percent"] as? Int { details.append("\(memory)% memory used") }
                if let load = host["load_1m"] as? Double { details.append("1 min load \(load)") }
                report.resources = details.joined(separator: " · ")
                if !report.readOnly, let wake = host["wake"] as? [String: Any] {
                    report.wakeID = wake["id"] as? String
                    report.wakeName = wake["name"] as? String
                }
            }
            return report
        } catch {
            return MachineReport(issue: "Unavailable · Check connection")
        }
    }
}

struct MachineSession: Identifiable {
    let profile: ConnectionProfile
    let target: ZedTarget
    let thread: NativeThread
    var id: [String] { [profile.id.uuidString, target.id, target.instanceID ?? "", target.epoch ?? "", thread.id] }
    var activity: SessionActivity { SessionActivity(thread) }
    var key: String { SessionLibrary.key(profile: profile.gatewayID, target: target.id, thread: thread.id) }
    func matches(_ query: String) -> Bool {
        if query.isEmpty { return thread.desktopSelected || activity.inProgress || activity.attention }
        return [profile.name, target.label, target.desktopDescription ?? "", thread.title, thread.agentName].contains { $0.localizedCaseInsensitiveContains(query) }
    }
}

struct MachinesSection: View {
    private enum Filter: String, CaseIterable {
        case current = "Current", running = "Running", attention = "Attention", shared = "Shared"
    }
    @State private var filter = Filter.current
    @Environment(\.scenePhase) private var scene
    @EnvironmentObject private var profiles: ProfileStore
    @EnvironmentObject private var session: SessionManager
    @EnvironmentObject private var library: SessionLibrary
    var dashboard = false
    var search: String? = nil
    @State private var reports: [UUID: MachineReport] = [:]
    @State private var collapsed = Set<UUID>()
    @State private var query = ""
    @State private var opening = false
    @State private var editing = false
    private struct MonitorKey: Equatable {
        let routes: [ConnectionProfile]
        let active: Bool
    }
    private var routes: [ConnectionProfile] { profiles.monitoredRoutes }
    private var shared: [MachineSession] {
        var sessions: [MachineSession] = routes.flatMap { profile -> [MachineSession] in
            let targets = (reports[profile.id]?.targets ?? []).filter(\.hasLiveIdentity)
            return targets.flatMap { target -> [MachineSession] in
                (target.sessions ?? []).map { MachineSession(profile: profile, target: target, thread: $0) }
            }
        }
        if dashboard, session.state == .live, let profile = session.profile,
           !routes.contains(where: { $0.gatewayID == profile.gatewayID }) {
            for target in session.targets where target.hasLiveIdentity {
                let threads = target.id == session.targetID ? session.threads : (target.sessions ?? [])
                sessions += threads.map { MachineSession(profile: profile, target: target, thread: $0) }
            }
        }
        return sessions.filter { !library.archived.contains($0.key) && !library.removed.contains($0.key) }
    }
    private var searching: Bool { !(search ?? "").isEmpty }
    private var results: [MachineSession] {
        let search = (self.search ?? query).trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = shared.filter { row in
            guard search.isEmpty || row.matches(search) else { return false }
            if searching { return true }
            switch filter {
            case .current: return row.matches(search)
            case .running: return row.activity.running
            case .attention: return row.activity.attention
            case .shared: return true
            }
        }
        return matches.sorted { $0.activity.priority < $1.activity.priority }
    }
    var body: some View {
        Section {
            if dashboard && !searching && !reports.isEmpty {
                let active = results.map(\.activity)
                MetricStrip(values: [
                    ("Attention", active.filter(\.attention).count, ZLTheme.warning),
                    ("Running", active.filter(\.running).count, ZLTheme.healthy),
                    ("Machines", Set(shared.map { $0.profile.gatewayID }).count, ZLTheme.focus)
                ]).accessibilityIdentifier("machine-counts")
                Text((search ?? query).isEmpty ? "Current sessions on responding machines" : "Matching sessions on responding machines")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !searching { machineControls }
            ForEach(routes.filter { !searching || $0.name.localizedCaseInsensitiveContains(search ?? "") }) { profile in
                HStack {
                    Button {
                        if !collapsed.insert(profile.id).inserted { collapsed.remove(profile.id) }
                    } label: {
                        Image(systemName: collapsed.contains(profile.id) ? "chevron.right" : "chevron.down")
                            .frame(width: 32, height: 44)
                    }.buttonStyle(.borderless).accessibilityLabel("Toggle machine details")
                    Image(systemName: "desktopcomputer")
                        .foregroundStyle(reports[profile.id].map { $0.issue == nil ? ZLTheme.healthy : ZLTheme.warning } ?? ZLTheme.muted)
                    VStack(alignment: .leading) {
                        Text(profile.name).font(.headline)
                        if collapsed.contains(profile.id) {
                            Text(reports[profile.id].map(status) ?? "Checking…").font(.caption)
                        } else if let report = reports[profile.id] {
                            if let ms = report.elapsedMS {
                                Text("Registry response · \(ms) ms").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            ForEach(Array(Set(report.targets.compactMap(\.desktopDescription))).sorted(), id: \.self) { host in
                                Text(host).font(.subheadline)
                            }
                            Text(status(report)).font(.caption).foregroundStyle(.secondary)
                            if !report.resources.isEmpty {
                                Text(report.resources).font(.caption2).foregroundStyle(.secondary)
                            }
                            if let id = report.wakeID, let name = report.wakeName {
                                MachineWake(profile: profile, identifier: id, name: name).id(id)
                            }
                        } else { Text("Checking…").font(.caption) }
                    }
                    Spacer()
                    if let date = reports[profile.id]?.checked { Text(date, style: .time).font(.caption2) }
                }
            }
            if !routes.isEmpty || dashboard {
                if dashboard && !searching {
                    NavigationLink {
                        AgentPlanView(plan: session.agentPlan, rows: shared)
                    } label: { Label("Coordinate agents", systemImage: "person.2") }
                    Picker("Agent status", selection: $filter) {
                        ForEach(Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented)
                    AgentBreakdown(rows: results)
                }
                if search == nil {
                    TextField("Search machines, projects and sessions", text: $query)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                }
                if results.isEmpty {
                    Text((search ?? query).isEmpty ? "No current sessions. Search to include idle sessions." : "No matching sessions.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(results.filter { searching || !collapsed.contains($0.profile.id) }) { row in
                    Button {
                        opening = true
                        Task {
                            defer { opening = false }
                            if await session.openMachine(row) { profiles.markUsed(row.profile) }
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(row.activity.rawValue).font(.caption.bold())
                                .foregroundStyle(row.activity.attention ? ZLTheme.warning : ZLTheme.focus)
                            Text(row.thread.title).foregroundStyle(.primary).lineLimit(2)
                            Text("\(row.thread.agentName) · \(row.profile.name) / \(row.target.label)").font(.caption).foregroundStyle(.secondary)
                        }
                    }.disabled(opening || session.state == .connecting)
                }
                if !session.issue.isEmpty { Text(session.issue).font(.footnote).foregroundStyle(ZLTheme.warning) }
            }
        } header: { Text("Machines") }
        .task(id: MonitorKey(routes: routes, active: scene == .active)) {
            let snapshot = routes
            reports.removeAll()
            guard scene == .active, !snapshot.isEmpty else { return }
            while !Task.isCancelled {
                for index in stride(from: 0, to: snapshot.count, by: 3) {
                    guard !Task.isCancelled else { return }
                    let group = snapshot.dropFirst(index).prefix(3)
                    await withTaskGroup(of: (UUID, MachineReport).self) { tasks in
                        for route in group {
                            tasks.addTask { (route.id, await MachineReport.load(route)) }
                        }
                        for await (id, report) in tasks where !Task.isCancelled { reports[id] = report }
                    }
                }
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
            }
        }
    }

    private var machineControls: some View {
        DisclosureGroup("Monitor machines", isExpanded: $editing) {
            Text("Pick one connection per computer. Live checks run on this screen. With alerts enabled, these routes also receive your Apple Push registration. Tap an alert to open its route. Disable alerts before removing a route to unregister it.")
                .font(.footnote).foregroundStyle(.secondary)
            ForEach(profiles.profiles) { profile in
                Toggle(isOn: Binding(get: { routes.contains(profile) },
                                     set: { profiles.monitor(profile, enabled: $0) })) {
                    Text(profile.name)
                    Text(profile.endpoint).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func status(_ report: MachineReport) -> String {
        if let issue = report.issue { return issue }
        let live = report.targets.filter(\.hasLiveIdentity)
        if live.isEmpty { return "Gateway online · No active projects" }
        let phases = live.flatMap { $0.sessions ?? [] }.map { SessionActivity($0) }
        let counts = "\(live.count) online · \(phases.filter(\.running).count) running · \(phases.filter(\.attention).count) need attention"
        return counts + (report.readOnly ? " · Read only" : "") + (live.contains { $0.sessions == nil } ? " · Partial data" : "")
    }
}

private struct MachineWake: View {
    let profile: ConnectionProfile
    let identifier: String
    let name: String
    @State private var confirm = false
    @State private var busy = false
    @State private var message = ""

    var body: some View {
        Button("Wake \(name)") { confirm = true }
            .buttonStyle(.borderless).disabled(busy)
            .confirmationDialog("Send a wake packet for \(name) from \(profile.name)?",
                                isPresented: $confirm, titleVisibility: .visible) {
                Button("Send packet") {
                    busy = true
                    Task {
                        defer { busy = false }
                        do {
                            guard let token = await CredentialVault.shared.read(profile) else { throw GatewayFailure.invalidResponse }
                            let client = GatewayClient(profile: profile, token: token)
                            let result = try await client.rpc("machine.wake", params: ["id": identifier])
                            guard result["sent"] as? Bool == true else { throw GatewayFailure.invalidResponse }
                            message = "Packet sent. Check the other computer for startup."
                        } catch {
                            message = "Wake unconfirmed. Check the computer. Limit one per minute."
                        }
                    }
                }
            }
        if !message.isEmpty { Text(message).font(.caption2) }
    }
}

struct SessionDashboard: View {
    enum Action { case newSession, projects, activity, connections }
    let canCreate: Bool
    let open: (Action) -> Void
    @State private var query = ""
    private var search: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    @EnvironmentObject private var session: SessionManager
    @Environment(\.dismiss) private var dismiss

    @ViewBuilder private var homeActions: some View {
        Section {
            HStack {
                Label(session.desktopDescription ?? session.profile?.name ?? "No connection", systemImage: "desktopcomputer")
                    .font(.headline)
                Spacer()
                ConnectionStatusView(state: session.state)
            }
            MetricStrip(values: [
                ("Projects", session.targets.filter(\.hasLiveIdentity).count, ZLTheme.focus),
                ("Unread", session.unreadNotices.count, ZLTheme.warning),
                ("Unconfirmed", session.otherReceipts.count + (session.pending == nil || session.sending ? 0 : 1), ZLTheme.muted)
            ])
            if session.otherReceipts.count > 0 || (session.pending != nil && !session.sending) {
                Text("Review delivery in Sessions before resending anything.")
                    .font(.footnote).foregroundStyle(ZLTheme.warning)
            }
            if session.demoPreview { Text("Demo preview · sample data") }
        } header: { Text("Current connection") }
        Section {
            if canCreate { Button("New session", systemImage: "square.and.pencil") { open(.newSession) } }
            if !session.targets.isEmpty { Button("All workspaces", systemImage: "folder") { open(.projects) } }
            Button("Review activity", systemImage: "bell") { open(.activity) }
            Button("Manage connections", systemImage: "link") { open(.connections) }
        }
    }

    private var workspaceMatches: some View {
        Section("Workspaces") {
            ForEach(session.targets.filter { target in
                target.hasLiveIdentity && [target.label, target.desktopDescription ?? "", session.profile?.name ?? ""]
                    .contains { $0.localizedCaseInsensitiveContains(search) }
            }) { target in
                Button {
                    Task {
                        await session.selectTarget(target.id)
                        if session.targetID == target.id && session.state == .live { query = "" }
                    }
                } label: {
                    Label(target.displayName(in: session.targets), systemImage: "folder")
                }.disabled(target.id == session.targetID)
            }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if search.isEmpty { homeActions }
                if session.demoPreview && !search.isEmpty {
                    Section("Demo sessions") {
                        ForEach(session.threads.filter { $0.title.localizedCaseInsensitiveContains(search) }) { thread in
                            Button(thread.title) { session.notificationThreadID = thread.id }
                                .disabled(!["demo-nav", "demo-docs"].contains(thread.id))
                                .accessibilityIdentifier("dashboard-" + thread.id)
                        }
                    }
                } else if !session.demoPreview {
                    if session.state == .live {
                        if !search.isEmpty { workspaceMatches }
                        if search.isEmpty && session.selectedThreadID != nil {
                            NavigationLink {
                                UsagePanel()
                            } label: { Label("Model usage & hardware", systemImage: "gauge.with.dots.needle.67percent") }
                        }
                        if !session.readOnly && session.capabilities.contains("terminal.list") {
                            TerminalShelf(search: search)
                        }
                        if search.isEmpty && !session.readOnly && session.capabilities.contains("page.list") {
                            DesktopPreviews().id(session.operationScope)
                        }
                    }
                    MachinesSection(dashboard: true, search: search)
                }
            }
            .zlGroupedList()
            .navigationTitle("Home")
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "Machine, project, agent or terminal")
            .autocorrectionDisabled().textInputAutocapitalization(.never)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onChange(of: session.notificationThreadID) { _, id in if id != nil { dismiss() } }
        }
    }
}

private struct AgentBreakdown: View {
    let rows: [MachineSession]

    var body: some View {
        let groups = Dictionary(grouping: rows) { $0.thread.agentName }
        ForEach(groups.keys.sorted(), id: \.self) { agent in
            let matches = groups[agent] ?? []
            let active = matches.filter { $0.activity.running }.count
            let waiting = matches.filter { $0.activity.attention }.count
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(agent).font(.subheadline.bold())
                    Spacer()
                    Text("\(matches.count) sessions").font(.caption.monospacedDigit())
                }
                ProgressView(value: Double(active), total: Double(max(matches.count, 1))).tint(ZLTheme.healthy)
                Text("\(active) running · \(waiting) need attention · \(Set(matches.map { $0.profile.id }).count) machines")
                    .font(.caption).foregroundStyle(.secondary)
            }.accessibilityElement(children: .combine)
        }
    }
}
