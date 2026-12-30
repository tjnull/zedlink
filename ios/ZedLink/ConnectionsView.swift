import AVFoundation
import SwiftUI
import UIKit
import VisionKit

/// Pairing codes remain in memory only, and survive closing/reopening Add connection.
struct ConnectionDraft {
    var id = UUID()
    var name = "Desktop"
    var route: RouteKind = .tailscale
    var endpoint = ""
    var expectedID = ""
    var code = ""
    var deviceName = "iPhone"
    var editing = false
    init() {}
    init(_ profile: ConnectionProfile) {
        id = profile.id; name = profile.name; route = profile.route
        endpoint = profile.endpoint; expectedID = profile.gatewayID; editing = true
    }
}

struct ConnectionsView: View {
    @EnvironmentObject private var profiles: ProfileStore
    @EnvironmentObject private var session: SessionManager
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var diagnostics = ConnectionDiagnostics()
    @State private var showingAdd = false
    @State private var opening: DesktopWorkspace?
    @State private var path: [UUID] = []
    @Binding var draft: ConnectionDraft

    private var current: ConnectionProfile? {
        session.profile ?? (session.demoPreview ? nil : profiles.preferredProfile)
    }

    private var others: [ConnectionProfile] {
        session.demoPreview ? [] : profiles.profiles.filter { $0.id != current?.id }
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if session.demoPreview { ConnectionPreviewNotice() }
                if let current {
                    overview(current)
                    if !others.isEmpty {
                        Section("Other connections") {
                            ForEach(others) { profile in
                                savedRoute(profile)
                            }
                        }
                    }
                    if !session.demoPreview && scenePhase == .active {
                        MachinesSection()
                    }
                } else {
                    ContentUnavailableView {
                        Label("No connections", systemImage: "desktopcomputer")
                    } description: {
                        Text("Choose Pair a device in desktop Zed, then scan the QR code or paste the pairing link.")
                    } actions: {
                        Button("Add connection", systemImage: "plus") { showingAdd = true }
                            .buttonStyle(ZLPrimaryButtonStyle())
                            .accessibilityIdentifier("add-connection")
                    }
                    .listRowSeparator(.hidden)
                }
            }
            .connectionList()
            .navigationTitle("Connections")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if current != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Add connection", systemImage: "plus") { showingAdd = true }
                            .accessibilityIdentifier("add-connection")
                    }
                }
            }
            .navigationDestination(for: UUID.self) { id in
                ConnectionDetailView(profileID: id, diagnostics: diagnostics)
            }
            .sheet(isPresented: $showingAdd) { AddConnectionView(draft: $draft) }
            .alert(item: $opening) { item in
                Alert(title: Text("Open \(item.name) on the desktop?"),
                      message: Text("Complete any sign-in or workspace trust prompts in Zed. Threads stay private until shared."),
                      primaryButton: .default(Text("Open")) { Task { await session.openDesktop(item) } },
                      secondaryButton: .cancel())
            }
        }
        .onChange(of: current) { _, _ in diagnostics.resetChecks() }
        .onChange(of: session.targetID) { _, _ in diagnostics.resetChecks() }
        .onChange(of: session.instanceID) { _, _ in diagnostics.resetChecks() }
        .onChange(of: session.epoch) { _, _ in diagnostics.resetChecks() }
        #if DEBUG
        .onAppear {
            if session.demoPreview, let current {
                diagnostics.loadPreview(for: current)
            }
        }
        #endif
    }

    @ViewBuilder private func overview(_ profile: ConnectionProfile) -> some View {
        let selected = session.profile?.id == profile.id
        let live = selected && session.state == .live
        Section {
            NavigationLink(value: profile.id) {
                ConnectionHeading(profile: profile, state: selected ? session.state : nil,
                                  viewOnly: live && session.readOnly)
            }
            .accessibilityIdentifier("connection-details-\(profile.id)")
            .accessibilityLabel("\(profile.name), \(selected ? session.state.label : "Saved"), \(profile.route.rawValue)")
            .accessibilityValue([live ? session.desktopDescription : nil, live && session.readOnly ? "View only" : nil,
                                  profile.endpoint].compactMap { $0 }.joined(separator: ", "))
            .accessibilityHint("Opens connection details and diagnostics")
            if selected && !session.issue.isEmpty {
                ConnectionProblem(message: session.issue)
            }
            if !live && session.state != .connecting {
                ConnectionButton(profile: profile)
            }
            Button {
                path.append(profile.id)
                Task { await diagnostics.checkConnection(profile, session: session) }
            } label: {
                ConnectionCheckLabel(profile: profile, diagnostics: diagnostics)
            }
            .buttonStyle(.plain)
            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
            .disabled(diagnostics.checking || session.demoPreview || session.state == .connecting)
            .accessibilityIdentifier("check-connection")
            .accessibilityHint("Opens details and tests the connection")
        }
        .listRowBackground(ZLTheme.background)

        if selected && !session.targets.isEmpty {
            Section("Workspaces") {
                ForEach(workspaces) { target in
                    WorkspaceRouteRow(target: target)
                }
            }
        }

        if selected && !session.readOnly && !session.desktopProjects.isEmpty {
            Section("Open on desktop") {
                ForEach(session.desktopProjects) { item in
                    Button {
                        opening = item
                    } label: {
                        HStack {
                            Label(item.name, systemImage: "folder")
                            Spacer()
                            Text(item.environment)
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if !session.desktopMessage.isEmpty {
                    Text(session.desktopMessage).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }

        let snapshot = diagnostics.checkedProfile == profile && diagnostics.hasSessions
        if live || snapshot {
            Section {
                ConnectionSessions(titles: live ? session.threads.map(\.title) : diagnostics.checkedThreads,
                                   checkedAt: live ? nil : diagnostics.checkedAt)
            }
        }
    }

    private var workspaces: [ZedTarget] {
        let selected = session.targetID
        func rank(_ target: ZedTarget) -> Int {
            guard target.available && !target.stale else { return 2 }
            return target.id == selected ? 0 : 1
        }
        return session.targets.sorted { rank($0) < rank($1) }
    }

    private func savedRoute(_ profile: ConnectionProfile) -> some View {
        // Keep the switch action independent from navigation, even inside a List.
        VStack(alignment: .leading, spacing: 0) {
            Button {
                path.append(profile.id)
            } label: {
                HStack(spacing: 12) {
                    ConnectionHeading(profile: profile, state: nil, compact: true)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                        .foregroundStyle(ZLTheme.muted).accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens connection details")
            .accessibilityIdentifier("connection-details-\(profile.id)")
            ConnectionButton(profile: profile).buttonStyle(.borderless)
        }
    }
}

private extension View {
    func connectionList() -> some View {
        listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(ZLTheme.background)
            .listSectionSpacing(.compact)
            .environment(\.defaultMinListRowHeight, 48)
    }
}

private struct ConnectionPreviewNotice: View {
    var body: some View {
        Text("DEMO PREVIEW · No live connection")
            .font(.caption.weight(.semibold)).foregroundStyle(ZLTheme.warning)
            .listRowSeparator(.hidden)
    }
}

private struct ConnectionCheckLabel: View {
    let profile: ConnectionProfile
    @ObservedObject var diagnostics: ConnectionDiagnostics

    private var matches: Bool { diagnostics.checkedProfile == profile }
    private var running: Bool { matches && diagnostics.checking }

    private var result: String? {
        guard matches, !running, let date = diagnostics.checkedAt else { return nil }
        let time = date.formatted(date: Calendar.current.isDateInToday(date) ? .omitted : .abbreviated,
                                  time: .shortened)
        return diagnostics.failed ? "Failed · \(time)" : "Passed · \(time)"
    }

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if running {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "waveform.path.ecg")
                }
            }
            .frame(width: 24)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(running ? "Checking connection…" : "Check connection")
                    .font(.subheadline.weight(.medium))
                if let result {
                    Text(result)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(diagnostics.failed ? ZLTheme.warning : ZLTheme.healthy)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold)).foregroundStyle(ZLTheme.muted)
                .accessibilityHidden(true)
        }
        .foregroundStyle(ZLTheme.focus)
        .fixedSize(horizontal: false, vertical: true)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(running ? "Checking connection" : "Check connection")
        .accessibilityValue(result ?? "")
    }
}

private struct ConnectionHeading: View {
    @EnvironmentObject private var session: SessionManager
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let profile: ConnectionProfile
    let state: LinkState?
    var viewOnly = false
    var compact = false
    var detail = false

    private var name: some View {
        Text(profile.name)
            .font(detail ? .title2.weight(.semibold) : .headline)
            .foregroundStyle(ZLTheme.ink)
            .accessibilityIdentifier("connection-name")
            .lineLimit(detail ? nil : 2)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var status: some View {
        if let state {
            ConnectionStatusView(state: state)
                .accessibilityIdentifier("connection-state")
                .fixedSize(horizontal: true, vertical: false)
        } else if !compact {
            Text("Saved").font(.subheadline).foregroundStyle(ZLTheme.muted)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private var desktop: String? {
        profile.id == session.profile?.id ? session.desktopDescription : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if dynamicTypeSize.isAccessibilitySize {
                name
                status
            } else {
                HStack(spacing: 10) {
                    name
                    Spacer(minLength: 0)
                    status
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "desktopcomputer").foregroundStyle(ZLTheme.focus)
                    .accessibilityHidden(true)
                Text([desktop, profile.route.rawValue, viewOnly ? "View only" : nil]
                    .compactMap { $0 }.joined(separator: " · "))
                    .foregroundStyle(ZLTheme.muted)
            }
            .font(.subheadline)
            .fixedSize(horizontal: false, vertical: true)
            if detail || compact || desktop == nil {
                Text(verbatim: profile.endpoint)
                    .font(.footnote.monospaced()).foregroundStyle(ZLTheme.muted)
                    .lineLimit(detail || dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, compact ? 4 : 10)
        .contentShape(Rectangle())
    }
}

private struct ConnectionProblem: View {
    let message: String
    var body: some View {
        let help = ConnectionHelp.forMessage(message)
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text(help?.title ?? "Connection needs attention").font(.subheadline.bold())
                Text(help?.detail ?? message).font(.footnote).foregroundStyle(ZLTheme.ink)
            }
        } icon: { Image(systemName: "exclamationmark.triangle") }
        .foregroundStyle(ZLTheme.warning)
    }
}

private struct ConnectionButton: View {
    let profile: ConnectionProfile
    @EnvironmentObject private var profiles: ProfileStore
    @EnvironmentObject private var session: SessionManager
    @State private var busy = false

    var body: some View {
        let selected = session.profile?.id == profile.id
        Button {
            busy = true
            profiles.markUsed(profile)
            Task {
                defer { busy = false }
                await session.connect(profile)
            }
        } label: {
            Label(selected ? "Reconnect" : "Connect", systemImage: selected ? "arrow.clockwise" : "link")
                .frame(minHeight: 44)
        }
        .disabled(busy || session.state == .connecting || session.demoPreview)
        .accessibilityIdentifier("connect-\(profile.id)")
        .accessibilityHint("Connects to \(profile.name)")
    }
}

private struct WorkspaceRouteRow: View {
    let target: ZedTarget
    @EnvironmentObject private var session: SessionManager

    var body: some View {
        let selected = session.targetID == target.id
        let available = target.available && !target.stale
        let active = selected && available && session.state == .live
        let caption = target.stale ? "Last known" : !target.available ? "Offline" :
            active ? "Selected" : selected ? "Reconnect" : "Switch"
        Button { Task { await session.selectTarget(target.id) } } label: {
            HStack(spacing: 12) {
                Image(systemName: active ? "folder.fill" : "folder")
                    .foregroundStyle(active ? ZLTheme.focus : ZLTheme.muted)
                VStack(alignment: .leading, spacing: 3) {
                    Text(target.displayName(in: session.targets)).font(.body.weight(.medium))
                        .foregroundStyle(ZLTheme.ink).lineLimit(2)
                    if let host = target.desktopDescription, host != session.desktopDescription {
                        Text(host).font(.caption).foregroundStyle(ZLTheme.muted)
                    }
                    Text(caption).font(.caption).foregroundStyle(active ? ZLTheme.focus : ZLTheme.muted)
                }
                Spacer(minLength: 0)
                if active {
                    Image(systemName: "checkmark").foregroundStyle(ZLTheme.focus)
                } else if available {
                    Image(systemName: "arrow.left.arrow.right").foregroundStyle(ZLTheme.muted)
                }
            }
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(active || !available || session.state == .connecting || session.demoPreview)
        .accessibilityIdentifier("switch-target-\(target.id)")
    }
}

private struct ConnectionSessions: View {
    let titles: [String]
    let checkedAt: Date?

    var body: some View {
        DisclosureGroup {
            if let checkedAt {
                Text("At last check · \(checkedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.footnote).foregroundStyle(ZLTheme.muted)
            }
            if titles.isEmpty {
                Text("Use /remote-control in a desktop Agent thread to share it here.")
                    .font(.footnote).foregroundStyle(ZLTheme.muted)
            }
            ForEach(titles.indices, id: \.self) { index in
                Text(titles[index]).font(.subheadline).lineLimit(2)
            }
        } label: {
            Label(checkedAt == nil ? "Shared sessions (\(titles.count))" : "Last checked sessions (\(titles.count))",
                  systemImage: "bubble.left.and.bubble.right")
                .frame(minHeight: 44)
        }
        .accessibilityIdentifier("shared-sessions")
    }
}

@MainActor private final class ConnectionDiagnostics: ObservableObject {
    @Published private(set) var checkStage: CheckStage?
    var checking: Bool { checkStage != nil }
    @Published private(set) var checkedProfile: ConnectionProfile?
    @Published private(set) var checkedAt: Date?
    @Published private(set) var checks: [ConnectionCheck] = []
    @Published private(set) var checkedThreads: [String] = []
    private var checkRun = UUID()

    var failed: Bool { checks.contains { !$0.passed } }
    var hasSessions: Bool { checks.contains { $0.id == .sessions && $0.passed } }

    #if DEBUG
    func loadPreview(for profile: ConnectionProfile) {
        let args = ProcessInfo.processInfo.arguments
        let failed = args.contains("--zedlink-check-failed")
        guard failed || args.contains("--zedlink-check-passed") else { return }
        checkedProfile = profile
        checkedAt = Date()
        checks = failed
            ? [ConnectionCheck(id: .https, detail: "Demo gateway unreachable", passed: false)]
            : CheckStage.allCases.map { ConnectionCheck(id: $0, detail: "Demo check passed", passed: true) }
    }
    #endif

    func resetChecks() {
        checkRun = UUID()
        checkStage = nil
        checks = []
        checkedThreads = []
        checkedProfile = nil
        checkedAt = nil
    }

    func checkConnection(_ profile: ConnectionProfile, session: SessionManager) async {
        guard !session.demoPreview, !checking, session.state != .connecting else { return }
        let run = UUID()
        checkRun = run
        checkStage = .https
        checkedProfile = profile
        checkedAt = nil
        checks = []
        checkedThreads = []
        defer {
            if checkRun == run {
                checkStage = nil
                checkedAt = Date()
            }
        }

        let client = GatewayClient(profile: profile, token: nil)
        do {
            let observedID = try await client.gatewayID()
            guard checkRun == run else { return }
            checks.append(.init(id: .https, detail: "Gateway answered over trusted HTTPS.", passed: true))
            checkStage = .identity
            guard observedID.caseInsensitiveCompare(profile.gatewayID) == .orderedSame else {
                checks.append(.init(id: .identity, detail: "The gateway ID changed. Review this saved address before sending a credential.", passed: false))
                return
            }
            checks.append(.init(id: .identity, detail: "Matches this saved connection.", passed: true))
        } catch {
            guard checkRun == run else { return }
            checks.append(.init(id: .https, detail: error.localizedDescription, passed: false))
            return
        }

        checkStage = .device
        guard let token = await CredentialVault.shared.read(profile) else {
            guard checkRun == run else { return }
            checks.append(.init(id: .device, detail: "No local credential is saved. Pair this iPhone again.", passed: false))
            return
        }
        guard checkRun == run else { return }
        let authorized = GatewayClient(profile: profile, token: token)
        let targets: [[String: Any]]
        let registry: [String: Any]
        do {
            registry = try await authorized.rpc("instance.list")
            guard checkRun == run else { return }
            guard let rows = registry["targets"] as? [[String: Any]] else { throw GatewayFailure.invalidResponse }
            targets = rows
            checks.append(.init(id: .device, detail: "Gateway accepted this device's credential.", passed: true))
        } catch {
            guard checkRun == run else { return }
            checks.append(.init(id: .device, detail: error.localizedDescription, passed: false))
            return
        }

        checkStage = .zed
        let preferredTargetID = session.profile?.id == profile.id
            ? (session.targetID ?? session.savedTargetID(for: profile))
            : session.savedTargetID(for: profile)
        let targetID = preferredTargetID ?? (registry["default_target_id"] as? String)
        let selectedTarget = targetID == nil
            ? targets.first(where: { $0["available"] as? Bool == true })
            : targets.first(where: { $0["target_id"] as? String == targetID })
        guard let target = selectedTarget,
              let selectedID = target["target_id"] as? String else {
            checks.append(.init(id: .zed, detail: "No Zed workspace is configured or available.", passed: false))
            return
        }
        guard target["available"] as? Bool == true else {
            checks.append(.init(id: .zed, detail: "The selected Zed workspace is offline. Open desktop Zed and its project.", passed: false))
            return
        }
        let targetClient = GatewayClient(profile: profile, token: token, targetID: selectedID)
        let instanceID: String
        let epoch: String
        do {
            let info = try await targetClient.rpc("instance.info")
            guard checkRun == run else { return }
            guard let currentInstance = info["instance_id"] as? String,
                  let currentEpoch = info["epoch"] as? String else { throw GatewayFailure.invalidResponse }
            instanceID = currentInstance
            epoch = currentEpoch
            checks.append(.init(id: .zed, detail: "\(target["label"] as? String ?? "Selected workspace") is responding.", passed: true))
        } catch {
            guard checkRun == run else { return }
            checks.append(.init(id: .zed, detail: error.localizedDescription, passed: false))
            return
        }

        checkStage = .sessions
        do {
            let result = try await targetClient.rpc("thread.list")
            guard checkRun == run else { return }
            guard result["instance_id"] as? String == instanceID,
                  result["epoch"] as? String == epoch else {
                throw GatewayFailure.native("Desktop Zed restarted during the check. Run checks again.")
            }
            guard let rows = result["threads"] as? [[String: Any]] else { throw GatewayFailure.invalidResponse }
            checkedThreads = rows.map { $0["title"] as? String ?? "Untitled Agent thread" }
            checks.append(.init(id: .sessions, detail: rows.isEmpty
                                ? "None exposed. Use /remote-control in a desktop Agent thread."
                                : "\(rows.count) exposed session\(rows.count == 1 ? "" : "s") available.", passed: true))
        } catch {
            guard checkRun == run else { return }
            checks.append(.init(id: .sessions, detail: error.localizedDescription, passed: false))
        }
    }
}

private enum CheckStage: String, Identifiable, CaseIterable {
    case https = "Private HTTPS"
    case identity = "Gateway identity"
    case device = "Paired device"
    case zed = "Desktop Zed"
    case sessions = "Shared sessions"

    var id: Self { self }
    var symbol: String {
        switch self {
        case .https: "lock"
        case .identity: "checkmark.shield"
        case .device: "iphone"
        case .zed: "desktopcomputer"
        case .sessions: "bubble.left.and.bubble.right"
        }
    }
}

private struct ConnectionCheck {
    let id: CheckStage
    let detail: String
    let passed: Bool
}

private struct ConnectionPath: View {
    let profile: ConnectionProfile
    @ObservedObject var diagnostics: ConnectionDiagnostics
    @EnvironmentObject private var session: SessionManager

    private var matches: Bool { diagnostics.checkedProfile == profile }
    private var running: Bool { matches && diagnostics.checking }

    var body: some View {
        Section("Connection path") {
            VStack(alignment: .leading, spacing: 0) {
                if matches, let date = diagnostics.checkedAt {
                    Text("Last checked \(date.formatted(date: .abbreviated, time: .shortened))")
                        .font(.footnote).foregroundStyle(ZLTheme.muted).padding(.bottom, 12)
                } else if !running {
                    Text("Run a check to verify each step.")
                        .font(.footnote).foregroundStyle(ZLTheme.muted).padding(.bottom, 12)
                }
                ForEach(CheckStage.allCases) { step in
                    let result = matches ? diagnostics.checks.first { $0.id == step } : nil
                    ConnectionPathStep(step: step, result: result,
                                       pending: running && diagnostics.checkStage == step,
                                       skipped: matches && diagnostics.failed && result == nil)
                }
                Button {
                    Task { await diagnostics.checkConnection(profile, session: session) }
                } label: {
                    Label(running ? "Checking…" : matches ? "Check again" : "Check connection",
                          systemImage: "waveform.path.ecg")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(ZLPrimaryButtonStyle())
                .disabled(session.demoPreview || diagnostics.checking || session.state == .connecting)
                .padding(.top, 12)
                .accessibilityIdentifier("run-connection-check")
            }
            .padding(.vertical, 6)
        }
    }
}

private struct ConnectionPathStep: View {
    let step: CheckStage
    let result: ConnectionCheck?
    let pending: Bool
    let skipped: Bool

    private var color: Color {
        if let result { return result.passed ? ZLTheme.healthy : ZLTheme.warning }
        return pending ? ZLTheme.focus : ZLTheme.muted
    }

    private var status: String {
        if let result { return result.passed ? "Passed" : "Failed" }
        if skipped { return "Skipped" }
        return pending ? "Checking" : "Not checked"
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Group {
                if pending {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: result.map { $0.passed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill" } ?? step.symbol)
                        .foregroundStyle(color)
                }
            }
            .frame(width: 26, height: 26)
            VStack(alignment: .leading, spacing: 3) {
                Text(step.rawValue).font(.subheadline.weight(.semibold))
                    .foregroundStyle(skipped ? ZLTheme.muted : ZLTheme.ink)
                    .frame(minHeight: 26)
                if let result {
                    Text(result.detail).font(.footnote)
                        .foregroundStyle(result.passed ? ZLTheme.muted : ZLTheme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                } else if skipped {
                    Text("Skipped").font(.footnote).foregroundStyle(ZLTheme.muted)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, step == .sessions ? 0 : 14)
        .background(alignment: .topLeading) {
            if step != .sessions {
                Rectangle().fill(ZLTheme.line).frame(width: 1)
                    .padding(.leading, 12.5).padding(.top, 27)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(step.rawValue), \(status)")
        .accessibilityValue(result?.detail ?? "")
        .accessibilityIdentifier("connection-step-\(step)")
    }
}

private struct ConnectionDetailView: View {
    let profileID: UUID
    @ObservedObject var diagnostics: ConnectionDiagnostics
    @EnvironmentObject private var profiles: ProfileStore
    @EnvironmentObject private var session: SessionManager
    @Environment(\.dismiss) private var dismiss
    @State private var editing = false
    @State private var draft = ConnectionDraft()
    @State private var removing = false

    private var profile: ConnectionProfile? {
        if session.demoPreview { return session.profile?.id == profileID ? session.profile : nil }
        return profiles.profiles.first { $0.id == profileID }
    }

    private var busy: Bool { session.state == .connecting || diagnostics.checking || session.demoPreview }

    var body: some View {
        List {
            if session.demoPreview { ConnectionPreviewNotice() }
            if let profile {
                let selected = session.profile?.id == profile.id
                let live = selected && session.state == .live
                Section {
                    ConnectionHeading(profile: profile, state: selected ? session.state : nil,
                                      viewOnly: live && session.readOnly, detail: true)
                        .textSelection(.enabled)
                        .accessibilityElement(children: .contain)
                    if selected && !session.issue.isEmpty {
                        ConnectionProblem(message: session.issue)
                    }
                    ConnectionButton(profile: profile).disabled(busy)
                }
                .listRowBackground(ZLTheme.surface)

                ConnectionPath(profile: profile, diagnostics: diagnostics)

                if live || (diagnostics.checkedProfile == profile && diagnostics.hasSessions) {
                    ConnectionSessions(titles: live ? session.threads.map(\.title) : diagnostics.checkedThreads,
                                       checkedAt: live ? nil : diagnostics.checkedAt)
                }

                Section("Configuration") {
                    DisclosureGroup {
                        Text(profile.route.guidance).font(.footnote).foregroundStyle(ZLTheme.muted)
                    } label: {
                        Label("Route setup", systemImage: "network")
                    }
                    DisclosureGroup {
                        Text(profile.gatewayID).font(.footnote.monospaced()).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("ZedLink verifies HTTPS and the gateway ID before sending a credential. Manage remote permissions in desktop Zed.")
                            .font(.footnote).foregroundStyle(ZLTheme.muted)
                    } label: {
                        Label("Identity & access", systemImage: "lock.shield")
                    }
                }
                Section {
                    Button("Remove saved connection", systemImage: "trash", role: .destructive) { removing = true }
                        .frame(minHeight: 44).disabled(busy)
                        .accessibilityIdentifier("remove-connection")
                }
            } else { Text("This connection was removed.") }
        }
        .connectionList()
        .navigationTitle("Connection details")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let profile {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Edit") { draft = ConnectionDraft(profile); editing = true }
                        .disabled(busy).accessibilityIdentifier("edit-connection")
                }
            }
        }
        .sheet(isPresented: $editing) { AddConnectionView(draft: $draft) }
        .confirmationDialog("Remove this saved connection?", isPresented: $removing) {
            Button("Remove connection", role: .destructive) {
                guard !session.demoPreview, let profile else { return }
                if diagnostics.checkedProfile == profile { diagnostics.resetChecks() }
                if session.profile?.id == profile.id { session.disconnect() }
                Task { await profiles.remove(profile); dismiss() }
            }
        } message: {
            if let profile {
                let linked = profiles.profiles.contains { $0.id != profile.id && $0.gatewayID.caseInsensitiveCompare(profile.gatewayID) == .orderedSame }
                Text(linked
                     ? "This deletes this address, its drafts and delivery records. Other addresses keep the shared credential. Remote access stays enabled."
                     : "This deletes the address, drafts, delivery records, local history and credential. To revoke remote access, remove the device on the workstation.")
            }
        }
    }
}

struct AddConnectionView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var profiles: ProfileStore
    @EnvironmentObject private var session: SessionManager
    // Keep keyboard edits inside the sheet. Writing every character through the
    // root TabView can render an older value back into the focused text field.
    @Binding private var retainedDraft: ConnectionDraft
    @State private var draft: ConnectionDraft

    init(draft: Binding<ConnectionDraft>) {
        _retainedDraft = draft
        _draft = State(initialValue: draft.wrappedValue)
    }

    private var name: String { get { draft.name } nonmutating set { draft.name = newValue } }
    private var route: RouteKind { get { draft.route } nonmutating set { draft.route = newValue } }
    private var endpoint: String { get { draft.endpoint } nonmutating set { draft.endpoint = newValue } }
    private var expectedID: String { get { draft.expectedID } nonmutating set { draft.expectedID = newValue } }
    private var code: String { get { draft.code } nonmutating set { draft.code = newValue } }
    private var deviceName: String { get { draft.deviceName } nonmutating set { draft.deviceName = newValue } }
    @State private var issue = ""
    @State private var busy = false
    @State private var busyStage = ""
    @State private var showingScanner = false
    @State private var showingIdentity = false
    @State private var observedID = "" // the gateway identity seen by the last Test; never kept in the draft

    private var candidate: ConnectionProfile {
        ConnectionProfile(id: draft.id, name: name.trimmingCharacters(in: .whitespacesAndNewlines), route: route,
                          endpoint: endpoint.trimmingCharacters(in: .whitespacesAndNewlines),
                          gatewayID: expectedID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    private var savedGateway: ConnectionProfile? {
        profiles.profiles.first {
            $0.gatewayID.caseInsensitiveCompare(expectedID.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                if !issue.isEmpty {
                    Section("Connection diagnostic") {
                        Label {
                            Text(issue).foregroundStyle(ZLTheme.ink).fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: issue.hasPrefix("HTTPS and gateway identity verified") ? "checkmark.circle" : "exclamationmark.triangle")
                                .foregroundStyle(issue.hasPrefix("HTTPS and gateway identity verified") ? ZLTheme.healthy : ZLTheme.warning)
                        }
                        if issue.hasPrefix("Gateway request timed out") ||
                            issue.hasPrefix("Could not connect to the gateway") ||
                            issue.hasPrefix("Gateway connection dropped") {
                            Text("If Safari opens this HTTPS address but this test fails, retry while the phone's VPN is connected. No pairing code has been sent.")
                                .font(.footnote).foregroundStyle(ZLTheme.muted)
                        }
                    }
                }
                if session.demoPreview {
                    Text("Demo preview · Network checks and pairing disabled").font(.footnote).foregroundStyle(ZLTheme.warning)
                } else if !draft.editing { Section("Quick setup") {
                    Button("Scan workstation QR", systemImage: "qrcode.viewfinder") { Task { await scanPairingLink() } }
                        .disabled(!DataScannerViewController.isSupported || busy).accessibilityIdentifier("scan-pairing-qr")
                    Button("Use pairing link from clipboard", systemImage: "doc.on.clipboard") {
                        if let link = UIPasteboard.general.string { applyPairingLink(link) }
                        else { issue = "Copy the desktop pairing link first." }
                    }.disabled(busy)
                    if !DataScannerViewController.isSupported {
                        Text("QR scanning needs a supported iPhone camera. Paste the desktop link or enter the address below.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                }
                Section("Route") {
                    Picker("Connection type", selection: $draft.route) {
                        ForEach(RouteKind.allCases) { Text($0.rawValue).tag($0) }
                    }.disabled(busy)
                    Text(route.guidance).font(.footnote).foregroundStyle(.secondary)
                }
                Section("Gateway") {
                    TextField("Name", text: $draft.name)
                        .disabled(busy)
                    TextField("https://hostname:port", text: $draft.endpoint)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                        .disabled(busy)
                        .accessibilityIdentifier("gateway-endpoint")
                    Button("Test HTTPS endpoint") { Task { await testEndpoint() } }
                        .disabled(busy || session.demoPreview).accessibilityIdentifier("test-connection")
                    
                    DisclosureGroup("Gateway identity", isExpanded: $showingIdentity) {
                        if !observedID.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Observed gateway ID").font(.footnote).foregroundStyle(ZLTheme.muted)
                                Text(observedID).font(.footnote.monospaced()).textSelection(.enabled)
                            }
                        }
                        TextField("Expected gateway ID from workstation", text: $draft.expectedID)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .disabled(draft.editing || busy).accessibilityIdentifier("expected-gateway-id")
                    }
                }
                Section(draft.editing ? "Save connection" : "Pair this iPhone") {
                    if savedGateway != nil {
                        Button(draft.editing ? "Save changes and connect" : "Save another address") { Task { await saveExistingRoute() } }
                            .disabled(session.demoPreview || busy || observedID.isEmpty || observedID.caseInsensitiveCompare(expectedID) != .orderedSame)
                            .accessibilityIdentifier("save-existing-route")
                        Text("This gateway is already paired. Save this address as another connection and reuse its protected Keychain credential.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if !draft.editing {
                    TextField("Device name", text: $draft.deviceName)
                        .disabled(busy)
                    SecureField("10-digit pairing code", text: $draft.code)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.numberPad)
                        .disabled(busy)
                        .accessibilityIdentifier("pairing-code")
                    if !code.isEmpty {
                        Label("One-time code loaded", systemImage: "checkmark.circle")
                            .font(.footnote).foregroundStyle(ZLTheme.healthy)
                    }
                    Text(pairingNextStep)
                        .font(.footnote).foregroundStyle(ZLTheme.muted)
                    Button("Pair and save") { Task { await pair() } }
                        .disabled(session.demoPreview || busy || observedID.isEmpty || observedID.caseInsensitiveCompare(candidate.gatewayID) != .orderedSame || code.isEmpty)
                        .buttonStyle(ZLPrimaryButtonStyle())
                        .accessibilityIdentifier("pair-and-save")
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if busy {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(busyStage).font(.footnote).foregroundStyle(ZLTheme.ink)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 18).padding(.vertical, 12)
                    .frame(maxWidth: .infinity)
                    .background(ZLTheme.background)
                    .accessibilityIdentifier("connection-progress")
                }
            }
            .navigationTitle(draft.editing ? "Edit connection" : "Add connection").navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(busy)
            .onDisappear { retainedDraft = draft }
            .onChange(of: endpoint) { _, _ in observedID = "" }
            .onChange(of: expectedID) { _, _ in
                if !observedID.isEmpty { issue = identityIssue }
            }
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Close") { dismiss() }.disabled(busy) } }
            .sheet(isPresented: $showingScanner) {
                NavigationStack {
                    PairingQRScanner(onPayload: { showingScanner = false; applyPairingLink($0) },
                                     onError: { showingScanner = false; issue = "Camera scanner unavailable: \($0)" })
                        .navigationTitle("Scan desktop QR")
                        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Cancel") { showingScanner = false } } }
                }
            }
        }
    }

    private func scanPairingLink() async {
        guard !busy else { return }
        busy = true; busyStage = "Opening camera…"
        defer { busy = false; busyStage = "" }
        guard DataScannerViewController.isSupported else {
            issue = "This iPhone does not support live QR scanning. Use the clipboard or manual fields."; return
        }
        guard await AVCaptureDevice.requestAccess(for: .video), DataScannerViewController.isAvailable else {
            issue = "Allow camera access for ZedLink in iPhone Settings, or use the clipboard."; return
        }
        showingScanner = true
    }

    private func applyPairingLink(_ value: String) {
        guard let components = URLComponents(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
              components.scheme == "https", components.host != nil,
              components.user == nil, components.password == nil, components.query == nil,
              components.path.isEmpty || components.path == "/", let fragment = components.fragment,
              let query = URLComponents(string: "?\(fragment)")?.queryItems,
              Set(query.map(\.name)).count == query.count,
              (Set(query.map(\.name)) == Set(["gateway"]) || Set(query.map(\.name)) == Set(["v", "gateway", "pair"])),
              let gatewayID = query.first(where: { $0.name == "gateway" })?.value,
              UUID(uuidString: gatewayID) != nil,
              (query.count == 1 || (query.first(where: { $0.name == "v" })?.value == "1" &&
                                    query.first(where: { $0.name == "pair" })?.value?.count == 10 &&
                                    query.first(where: { $0.name == "pair" })?.value?.allSatisfy(\.isNumber) == true)) else {
            issue = "Scan the ZedLink desktop QR, or paste its HTTPS pairing link."; return
        }
        var endpointParts = components
        endpointParts.fragment = nil
        guard let address = endpointParts.url?.absoluteString else { issue = "The pairing address is invalid."; return }
        endpoint = address
        expectedID = gatewayID
        code = query.first(where: { $0.name == "pair" })?.value ?? ""
        observedID = ""
        issue = "Address and gateway identity loaded. Checking HTTPS before pairing."
        Task { await testEndpoint() }
    }

    private func testEndpoint() async {
        guard !busy else { return }
        busy = true; busyStage = "Checking gateway HTTPS…"
        defer { busy = false; busyStage = "" }; observedID = ""
        do {
            observedID = try await GatewayClient(profile: candidate, token: nil).gatewayID()
            if expectedID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let existing = profiles.profiles.first(where: { $0.gatewayID.caseInsensitiveCompare(observedID) == .orderedSame }) {
                expectedID = existing.gatewayID
            }
            showingIdentity = true
            issue = identityIssue
        } catch { issue = error.localizedDescription }
    }

    private var identityIssue: String {
        if candidate.gatewayID.isEmpty {
            return "HTTPS reached. Compare the observed gateway ID below with the ID shown on your workstation, then enter that expected ID."
        }
        if observedID.caseInsensitiveCompare(candidate.gatewayID) != .orderedSame {
            return "HTTPS reached, but this gateway ID differs from the workstation value. Check the address and expected ID before pairing."
        }
        if savedGateway != nil {
            return "HTTPS and gateway identity verified. Save this address using the existing device credential, or pair again with a fresh code."
        }
        return code.isEmpty
            ? "HTTPS and gateway identity verified. Enter a fresh one-time code, then choose Pair and save."
            : "HTTPS and gateway identity verified. Choose Pair and save to continue."
    }

    private var pairingNextStep: String {
        if observedID.isEmpty { return "Test HTTPS above before pairing. No code will be sent until the gateway identity is verified." }
        if expectedID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Compare the observed gateway ID with the workstation, then enter the expected ID under Gateway identity."
        }
        if observedID.caseInsensitiveCompare(candidate.gatewayID) != .orderedSame {
            return "The gateway IDs differ. Check the workstation identity and address before pairing."
        }
        if code.isEmpty { return "Use Pair a device on the workstation to get a fresh one-time code, then enter it above." }
        return "Identity verified. Pair and save will send the one-time code to this gateway."
    }

    private func pair() async {
        guard !busy else { return }
        busy = true; busyStage = "Verifying gateway and pairing this iPhone…"
        defer { busy = false; busyStage = "" }
        let profile = candidate
        guard !profile.name.isEmpty, observedID.caseInsensitiveCompare(profile.gatewayID) == .orderedSame else {
            issue = "Gateway ID differs from the workstation value. No pairing code was sent."; return
        }
        let shortCode = code.count == 10 && code.utf8.allSatisfy { $0 >= 48 && $0 <= 57 }
        let legacyCode = code.count == 64 && code.allSatisfy(\.isHexDigit)
        guard shortCode || legacyCode else { issue = "Enter the 10-digit one-use pairing code."; return }
        do {
            let paired = try await GatewayClient(profile: profile, token: nil).pair(code: code, deviceName: deviceName)
            code = ""
            try await CredentialVault.shared.write(paired.token, for: profile)
            let saved = profiles.save(profile)
            profiles.markUsed(saved)
            draft = ConnectionDraft()
            dismiss()
            let session = session
            Task { @MainActor in
                await session.connect(saved)
            }
        } catch { issue = error.localizedDescription }
    }

    private func saveExistingRoute() async {
        guard !busy else { return }
        busy = true; busyStage = "Checking saved device credential…"
        defer { busy = false; busyStage = "" }
        let profile = candidate
        guard observedID.caseInsensitiveCompare(profile.gatewayID) == .orderedSame, savedGateway != nil else {
            issue = "Test the new HTTPS address and confirm the same gateway identity first."; return
        }
        guard await CredentialVault.shared.read(profile) != nil else {
            issue = "The saved device credential is missing. Pair this device again once."; return
        }
        let saved = profiles.save(profile)
        profiles.markUsed(saved)
        draft = ConnectionDraft()
        dismiss()
        let session = session
        Task { @MainActor in
            await session.connect(saved)
        }
    }
}

