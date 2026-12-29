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
        return [profile.name, target.label, thread.title, thread.agentName].contains { $0.localizedCaseInsensitiveContains(query) }
    }
}

struct MachinesSection: View {
    @Environment(\.scenePhase) private var scene
    @EnvironmentObject private var profiles: ProfileStore
    @EnvironmentObject private var session: SessionManager
    @EnvironmentObject private var library: SessionLibrary
    var dashboard = false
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
    private var results: [MachineSession] {
        let sessions: [MachineSession] = routes.flatMap { profile -> [MachineSession] in
            let targets = (reports[profile.id]?.targets ?? []).filter(\.hasLiveIdentity)
            return targets.flatMap { target -> [MachineSession] in
                (target.sessions ?? []).map { MachineSession(profile: profile, target: target, thread: $0) }
            }
        }
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = sessions.filter {
            !library.archived.contains($0.key) && !library.removed.contains($0.key) &&
            $0.matches(search)
        }
        return matches.sorted { $0.activity.priority < $1.activity.priority }
    }
    var body: some View {
        Section {
            if dashboard && !reports.isEmpty {
                let active = results.map(\.activity)
                MetricStrip(values: [
                    ("Attention", active.filter(\.attention).count, ZLTheme.warning),
                    ("Running", active.filter(\.running).count, ZLTheme.healthy),
                    ("Machines", reports.values.filter { $0.issue == nil }.count, ZLTheme.focus)
                ]).accessibilityIdentifier("machine-counts")
                Text(query.isEmpty ? "Current sessions on responding machines" : "Matching sessions on responding machines")
                    .font(.caption).foregroundStyle(.secondary)
            }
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
            ForEach(routes) { profile in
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
            if !routes.isEmpty {
                TextField("Search machines, projects and sessions", text: $query)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                if results.isEmpty {
                    Text(query.isEmpty ? "No current sessions. Search to include idle sessions." : "No matching sessions.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(results.filter { !collapsed.contains($0.profile.id) }) { row in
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
                            Text("\(row.profile.name) / \(row.target.label)").font(.caption).foregroundStyle(.secondary)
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
    @EnvironmentObject private var session: SessionManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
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
                if !session.demoPreview { MachinesSection(dashboard: true) }
            }
            .zlGroupedList()
            .navigationTitle("Home")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onChange(of: session.notificationThreadID) { _, id in if id != nil { dismiss() } }
        }
    }
}
