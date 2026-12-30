import SwiftUI
import UIKit

struct SettingsView: View {
    @EnvironmentObject private var lock: DeviceLock
    @EnvironmentObject private var session: SessionManager
    @ObservedObject private var notifications = ApprovalNotifications.shared
    @AppStorage("zedlink.appearance") private var appearance = "dark"
    @AppStorage("zedlink.voiceSummary") private var voiceSummary = false
    @State private var showingSharedItems = false
    @AppStorage("zedlink.terminalWrap") private var wrapOutput = true
    @AppStorage("zedlink.terminalSize") private var terminalSize = 15
    @AppStorage("zedlink.terminalStartFocused") private var terminalStartFocused = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { session.showConnections = true } label: {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                ZLGlyph(symbol: "desktopcomputer", size: 38)
                                Text(session.profile?.name ?? "Connect to Zed").font(.headline)
                                Spacer()
                                if session.demoPreview { Text("Demo").foregroundStyle(ZLTheme.warning) }
                                else { ConnectionStatusView(state: session.state).fixedSize() }
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(ZLTheme.muted)
                            }
                            if let profile = session.profile {
                                Text(session.desktopDescription ?? "Desktop details unavailable")
                                    .font(.subheadline.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                                Text([profile.route.rawValue, session.readOnly ? "View only" : nil,
                                      session.targets.first(where: { $0.id == session.targetID })?.label]
                                    .compactMap { $0 }.joined(separator: " · "))
                                    .font(.footnote).foregroundStyle(ZLTheme.muted)
                            } else {
                                Text("Pair a desktop or choose a saved connection.").font(.footnote).foregroundStyle(ZLTheme.muted)
                            }
                        }.foregroundStyle(ZLTheme.ink).padding(.vertical, 6)
                    }.accessibilityIdentifier("settings-connections")
                }.listRowBackground(ZLTheme.surface)
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Appearance", systemImage: "circle.lefthalf.filled").font(.headline)
                        Picker("Appearance", selection: $appearance) {
                            Text("System").tag("system")
                            Text("OLED").tag("dark")
                            Text("Light").tag("light")
                        }.pickerStyle(.segmented).accessibilityIdentifier("settings-appearance")
                    }.padding(.vertical, 6)
                }
                Section("Alerts & privacy") {
                    Button("Shared items", systemImage: "tray.and.arrow.down") { showingSharedItems = true }
                        .disabled(session.demoPreview)
                        .sheet(isPresented: $showingSharedItems) { SharedItemsView(canImport: false) }
                    NavigationLink { NotificationSettingsView() } label: {
                        Label {
                            SettingsSummary(title: "Notifications", value: notifications.summary)
                        } icon: { ZLGlyph(symbol: "bell", tint: ZLTheme.warning) }
                    }
                    Toggle(isOn: Binding(get: { lock.enabled }, set: { lock.authenticate(setting: $0) })) {
                        Label("Lock on leaving ZedLink", systemImage: "lock")
                    }.disabled(lock.busy)
                    Toggle(isOn: Binding(get: { lock.verifyGrants }, set: { lock.changeGrantVerification($0) })) {
                        Label("Verify agent approvals", systemImage: "person.badge.shield.checkmark")
                    }.disabled(lock.busy)
                    Text("Confirm permission grants with biometrics or your device passcode. You can always decline immediately.")
                        .font(.footnote).foregroundStyle(.secondary)
                    if !lock.message.isEmpty { Text(lock.message).font(.footnote) }
                    if lock.enabled {
                        Text("Use biometrics or the device passcode to return. Notification previews and Live Activities remain separate.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section {
                    Toggle("Share agent counts with Siri and widgets", isOn: $voiceSummary)
                    Text("Add the small Agent status widget to CarPlay in iPhone Settings. It shows anonymous counts from the current workspace. Samples expire after 90 seconds.")
                    Text("Ask Siri to check agent status in ZedLink or draft a message in ZedLink. Review voice drafts under Shared items when parked.")
                } header: { Text("Siri & CarPlay") }
                Section("Terminal") {
                    TerminalPreferences(size: terminalSize)
                    Picker("Text size", selection: $terminalSize) {
                        ForEach(TerminalDisplay.sizes, id: \.self) { size in Text("\(size) pt").tag(size) }
                    }
                    Toggle("Wrap long lines", isOn: $wrapOutput)
                    Toggle("Start with controls hidden", isOn: $terminalStartFocused)
                    Text("Pinch to resize text. Tap the arrows beside the command line to restore controls.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Connection health") {
                    NavigationLink { ConnectionDiagnosticsView() } label: {
                        Label { Text("Diagnostics") } icon: { ZLGlyph(symbol: "waveform.path.ecg", tint: ZLTheme.healthy) }
                    }.disabled(session.demoPreview)
                    NavigationLink { ResumeTimingView() } label: {
                        Label { Text("Resume timing") } icon: { ZLGlyph(symbol: "timer") }
                    }
                }
                Section {
                    NavigationLink { SettingsHelpView() } label: {
                        Label { Text("Help & about") } icon: { ZLGlyph(symbol: "questionmark.circle", tint: ZLTheme.muted) }
                    }
                }
            }.zlGroupedList().navigationTitle("Settings").navigationBarTitleDisplayMode(.large)
                .task { await notifications.refreshStatus() }
        }
    }
}

private struct ResumeTimingView: View {
    private var runs: [[String: Int]] { ResumeTrace.recent }
    private var liveTimes: [Int] { runs.compactMap { $0["Live ready"] }.sorted() }
    private func milliseconds(_ run: [String: Int], _ stage: String) -> String {
        run[stage].map { String($0) } ?? "—"
    }

    var body: some View {
        List {
            Section("Recent foreground resumes") {
                Text("Timing is stored only on this iPhone. It contains no conversation text, gateway address, or device identifier.")
                    .font(.footnote).foregroundStyle(ZLTheme.muted)
                if liveTimes.isEmpty {
                    Text("Open a saved conversation, leave ZedLink, then return to collect timings.")
                } else {
                    LabeledContent("Median to live", value: "\(liveTimes[liveTimes.count / 2]) ms")
                    LabeledContent("Slowest to live", value: "\(liveTimes.last ?? 0) ms")
                }
            }
            Section("Last \(runs.count) attempts") {
                ForEach(Array(runs.enumerated()), id: \.offset) { index, run in
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Attempt \(index + 1)").font(.caption.monospaced())
                        Text("Saved view \(milliseconds(run, "Conversation visible")) ms · snapshot \(milliseconds(run, "Native snapshot ready")) ms · live \(milliseconds(run, "Live ready")) ms")
                            .font(.footnote).foregroundStyle(ZLTheme.muted)
                    }
                }
            }
        }.zlGroupedList().navigationTitle("Resume timing")
    }
}

private struct SettingsSummary: View {
    let title: String
    let value: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).foregroundStyle(ZLTheme.ink)
            Text(value).font(.caption).foregroundStyle(ZLTheme.muted).fixedSize(horizontal: false, vertical: true)
        }.padding(.vertical, 4)
    }
}

private struct NotificationSettingsView: View {
    @EnvironmentObject private var profiles: ProfileStore
    @EnvironmentObject private var session: SessionManager
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var notifications = ApprovalNotifications.shared
    @State private var busy = false
    @State private var result = ""
    @State private var pushTest = ""
    @ObservedObject private var watch = WatchRelay.shared
    @ObservedObject private var progress = LockScreenProgress.shared
    @AppStorage("zedlink.watchSummary") private var shareWatchSummary = false

    var body: some View {
        List {
            if notifications.enabled && notifications.permitted {
                backgroundDelivery
            }
            if notifications.needsProvider { webAlerts }
            let others = profiles.monitoredRoutes.filter {
                $0.gatewayID.caseInsensitiveCompare(session.profile?.gatewayID ?? "") != .orderedSame
            }
            if !others.isEmpty {
                Section("Other monitored machines") {
                    ForEach(others) { route in
                        VStack(alignment: .leading) {
                            Text(route.name)
                            Text(profiles.alertReports[route.id] ?? "Unchecked").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Button(notifications.enabled ? "Sync background alerts" : "Remove background alerts") {
                        Task { await profiles.syncMonitoredAlerts(excluding: session.profile?.gatewayID) }
                    }.disabled(profiles.syncingAlerts || session.demoPreview)
                    Text("Each gateway needs its own Apple Push setup. Open each machine to test delivery with your phone locked.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            Section("iPhone notifications") {
                Text(notifications.status).foregroundStyle(ZLTheme.muted)
                if !notifications.presentationIssue.isEmpty {
                    Label(notifications.presentationIssue, systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(ZLTheme.warning)
                }
                Text("Get alerts for approvals, questions and finished turns. Permission alone only covers updates while the app is connected.")
                    .font(.footnote).foregroundStyle(ZLTheme.muted)
                if notifications.blocked {
                    Button("Open iPhone notification settings", action: openSystemSettings)
                } else if !notifications.enabled {
                    Button("Enable alerts") {
                        run {
                            let allowed = try await notifications.enable()
                            if allowed {
                                await session.syncAPNs()
                                if !session.demoPreview { await profiles.syncMonitoredAlerts(excluding: session.profile?.gatewayID) }
                            }
                            result = allowed ? "" : "Permission was not granted."
                        }
                    }.disabled(busy)
                }
                if notifications.enabled {
                    if notifications.permitted {
                        Button("Test local alerts") {
                            run { try await notifications.sendTest(); result = "Test scheduled in three seconds. Check Notification Center if Focus hides the banner." }
                        }.disabled(busy)
                    }
                    Button("Disable alerts") {
                        notifications.disable(); result = ""
                        Task {
                            await LockScreenProgress.shared.stop()
                            await session.syncAPNs()
                            if !session.demoPreview { await profiles.syncMonitoredAlerts(excluding: session.profile?.gatewayID) }
                        }
                    }.disabled(busy)
                }
                if !notifications.blocked { Button("System notification settings", action: openSystemSettings) }
                if !result.isEmpty { Text(result).font(.caption) }
                if !notifications.lastError.isEmpty { Text(notifications.lastError).font(.caption).foregroundStyle(ZLTheme.danger) }
            }
            if Bundle.main.object(forInfoDictionaryKey: "NSSupportsLiveActivities") as? Bool == true {
                Section("Lock Screen progress") {
                    Label("Follow up to four agents", systemImage: "lock.rectangle")
                    ForEach(progress.follows) { item in
                        HStack {
                            VStack(alignment: .leading) {
                                Text("Agent \(item.slot) · \(AgentActivityAttributes.ContentState(phase: item.phase).title)")
                                Text(item.status).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Stop following") { Task { await progress.stop(id: item.id) } }
                                .buttonStyle(.borderless)
                        }
                    }
                    Text("While an agent is working, open the conversation menu and choose Follow on Lock Screen. Each activity shows its number, progress and elapsed time. Open ZedLink to review approvals.")
                        .font(.footnote).foregroundStyle(ZLTheme.muted)
                    if !notifications.backgroundReady {
                        Text("Set up Apple Push above to keep updating while your phone is locked.")
                            .font(.footnote).foregroundStyle(ZLTheme.warning)
                    }
                }
            }
            Section("Apple Watch") {
                Toggle("Share agent summary", isOn: $shareWatchSummary)
                Text("While the iPhone app is open, sync counts for the current workspace and numbered followed agents. No messages, names or credentials are shared.")
                    .font(.footnote).foregroundStyle(ZLTheme.muted)
                if shareWatchSummary { Text(watch.status).font(.caption) }
                LabeledContent("Apple Watch", value: notifications.permitted && notifications.enabled ? "System controlled" : "Enable alerts first")
                Text("Apple Watch can mirror these iPhone alerts. After starting the test below, lock the iPhone and keep the paired watch unlocked and on your wrist. Apple decides which one device receives the alert.")
                    .font(.footnote).foregroundStyle(ZLTheme.muted)
                if notifications.enabled && notifications.permitted {
                    Button("Test Apple Watch in 10 seconds") {
                        run {
                            try await notifications.sendAppleWatchTest()
                            result = "Watch test scheduled. Lock the iPhone now; check Watch app → Notifications if it stays on the phone."
                        }
                    }.disabled(busy).accessibilityIdentifier("test-apple-watch-notification")
                }
            }
            if !notifications.needsProvider && !notifications.backgroundReady { webAlerts }
        }.zlGroupedList().navigationTitle("Notifications").navigationBarTitleDisplayMode(.inline)
            .task {
                await notifications.refreshStatus()
                if notifications.enabled { await session.syncAPNs() }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    Task {
                        if notifications.enabled { await session.syncAPNs() }
                        else { await notifications.refreshStatus() }
                        if notifications.lastPushTest != "scheduled" { pushTest = "" }
                    }
                }
            }
            .task(id: pushTest) {
                guard !pushTest.isEmpty else { return }
                try? await Task.sleep(for: .seconds(13))
                guard !Task.isCancelled, scenePhase == .active else { return }
                await session.syncAPNs()
                pushTest = ""
            }
    }
    @ViewBuilder private var webAlerts: some View {
            if let profile = session.profile, let url = URL(string: profile.endpoint), url.scheme == "https",
               url.user == nil, url.password == nil, url.query == nil, url.fragment == nil {
                Section("Background alerts without an Apple key") {
                    Text("In Safari, choose Share → Add to Home Screen. Launch the Home Screen app, pair it and open Web alerts. Enable notifications, tap Test in 10 seconds and lock your phone. Alerts open the web app.")
                        .font(.footnote).foregroundStyle(ZLTheme.muted)
                    Link("Open gateway for web alerts", destination: url)
                }
            }
    }

    private var backgroundDelivery: some View {
        Section("Background delivery") {
            Label(notifications.backgroundReady ? "Apple Push registered" : "Background alerts need setup",
                  systemImage: notifications.backgroundReady ? "checkmark.circle.fill" : "bell.badge")
                .foregroundStyle(notifications.backgroundReady ? ZLTheme.focus : ZLTheme.warning)
                .accessibilityIdentifier("push-status")
            LabeledContent("Lock Screen", value: notifications.lockScreenAllowed ? "Allowed" : "Check Settings")
            LabeledContent("Apple device token", value: notifications.remoteToken != nil ? "Received" :
                (notifications.needsProvider ? "Setup needed" : "Not received"))
            LabeledContent("Gateway", value: notifications.needsProvider ? "Setup needed" :
                (notifications.backgroundReady ? "Registered" : "Not registered"))
            Text(notifications.nativePushStatus).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            if let gateway = session.profile?.gatewayID.lowercased() {
                DisclosureGroup("Delivery history") {
                    let history = notifications.pushHistory.filter { $0.gateway == gateway }
                    if history.isEmpty { Text("No push test observed yet.").foregroundStyle(.secondary) }
                    ForEach(history.prefix(10)) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.title).font(.subheadline.weight(.medium))
                            Text(entry.date, format: .dateTime.month().day().hour().minute().second())
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    Text("Times show when ZedLink observed a result. Apple acceptance alone doesn’t confirm delivery. Device receipts come from iOS and may disappear when alerts are cleared.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            if notifications.needsProvider {
                Text("On the workstation, run this command from the ZedLink folder. Keep your Apple signing key on the workstation.")
                    .font(.footnote)
                Text("python3 tools/zedlink_manager.py configure-apns")
                    .font(.footnote.monospaced()).textSelection(.enabled)
                Text("Use the app ID \(Bundle.main.bundleIdentifier ?? "dev.zedlink.app"). Restart the gateway and retry registration here.")
                    .font(.footnote)
            }
            if session.pushFailures > 0 {
                Label("The gateway reported push delivery failures. Check credentials and try a test.", systemImage: "exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(ZLTheme.warning)
            }
            if notifications.backgroundReady || notifications.lastPushTest == "expired" {
                Button("Test background alerts in 10 seconds") {
                    busy = true
                    pushTest = ""
                    Task {
                        defer { busy = false }
                        do {
                            let delayed = try await session.testAPNs()
                            pushTest = delayed ? "Lock your iPhone now. The gateway will send a test in 10 seconds."
                                : "This gateway sent the test immediately. Check Notification Center."
                        } catch { pushTest = error.localizedDescription }
                    }
                }.disabled(busy || session.profile == nil)
                if !pushTest.isEmpty { Text(pushTest).font(.footnote) }
            }
            Button("Retry native push registration") {
                if notifications.needsProvider { run { await session.syncAPNs() } }
                else { notifications.requestRemoteRegistration() }
            }.disabled(busy || session.profile == nil)
        }
    }

    private func openSystemSettings() {
        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
    }
    private func run(_ operation: @escaping @MainActor () async throws -> Void) {
        busy = true; result = ""
        Task {
            defer { busy = false }
            do { try await operation() } catch { result = error.localizedDescription }
        }
    }
}

private struct ConnectionDiagnosticsView: View {
    @EnvironmentObject private var session: SessionManager
    @Environment(\.scenePhase) private var scenePhase
    @State private var gateway = "Checking…"
    @State private var desktop = "Checking…"
    @State private var checkedAt: Date?
    @State private var verified = false
    @State private var online = false
    @State private var checking = false
    private var prefix: String { session.state == .live ? "" : "Last known · " }

    private var checkKey: [String] {
        [session.profile?.id.uuidString ?? "", session.profile?.endpoint ?? "", session.targetID ?? "",
         scenePhase == .active ? "active" : "paused"]
    }

    @MainActor private func checkRoute() async {
        guard let profile = session.profile, scenePhase == .active, !session.demoPreview else { return }
        let key = checkKey
        let client = GatewayClient(profile: profile, token: await CredentialVault.shared.read(profile))
        guard !Task.isCancelled, key == checkKey else { return }
        checking = true
        let start = Date()
        var gatewayResult = "Not verified"
        var desktopResult = "Unknown"
        var reachable = false
        var available = false
        do {
            try await client.verifyIdentity()
            reachable = true
            gatewayResult = "Verified · \(Int(Date().timeIntervalSince(start) * 1000)) ms"
            let result = try await client.rpc("instance.list")
            let targets = (result["targets"] as? [[String: Any]] ?? []).compactMap(ZedTarget.parse)
            if let target = targets.first(where: { $0.id == session.targetID }) {
                available = target.available
                desktopResult = available ? "Available" : "Offline"
            } else { desktopResult = "No matching workspace" }
        } catch {
            if reachable { desktopResult = "Check pairing or access" }
            else { gatewayResult = error.localizedDescription }
        }
        guard !Task.isCancelled, key == checkKey else { return }
        verified = reachable
        online = available
        gateway = gatewayResult
        desktop = desktopResult
        checkedAt = Date()
        checking = false
    }

    private func checkRow(_ title: String, _ value: String, ok: Bool) -> some View {
        LabeledContent {
            Text(value).multilineTextAlignment(.trailing).font(.subheadline)
        } label: {
            Label(title, systemImage: checkedAt == nil ? "clock" : ok ? "checkmark.circle.fill" : "exclamationmark.circle")
                .foregroundStyle(checkedAt == nil ? ZLTheme.muted : ok ? ZLTheme.healthy : ZLTheme.warning)
        }
    }
    private func capability(_ id: String) -> String {
        if session.capabilities.isEmpty { return "Unknown" }
        return prefix + (session.capabilities.contains(id) ? "Available" : "Unavailable")
    }
    var body: some View {
        List {
            if let profile = session.profile, !session.demoPreview {
                Section {
                    checkRow(profile.route.rawValue, checkedAt == nil ? "Checking…" : verified ? "Route reachable" : "Check route", ok: verified)
                    checkRow("Gateway", gateway, ok: verified)
                    checkRow("Desktop Zed", desktop, ok: online)
                    checkRow("Conversation", session.eventStreamLive ? "Streaming" : session.selectedThreadID == nil ? "No session" : "Stream inactive", ok: session.eventStreamLive)
                    if let checkedAt { Text("Checked \(checkedAt, style: .relative) ago").font(.caption).foregroundStyle(ZLTheme.muted) }
                } header: {
                    HStack {
                        Text("Live diagnostics")
                        Spacer()
                        if checking { ProgressView().controlSize(.small) }
                    }
                } footer: {
                    Text(profile.route.guidance)
                }
            }
            Section("Current connection") {
                ConnectionStatusView(state: session.state)
                if let profile = session.profile {
                    SettingsSummary(title: profile.name, value: profile.endpoint)
                    SettingsSummary(title: "Gateway identity", value: profile.gatewayID).textSelection(.enabled)
                    SettingsSummary(title: "Workspace", value: session.targets.first { $0.id == session.targetID }?.label ?? "Not selected")
                    if let id = session.targetID { SettingsSummary(title: "Project ID", value: id).textSelection(.enabled) }
                    Button("Reconnect") { Task { await session.refresh() } }.disabled(session.state == .connecting)
                } else { Text("Choose a connection to inspect access.") }
                if !session.issue.isEmpty { Text(session.issue).font(.caption).foregroundStyle(ZLTheme.danger) }
            }
            Section("Advertised access") {
                LabeledContent("Desktop page previews", value: capability("page.preview"))
                LabeledContent("Attachments", value: capability("thread.attachments"))
                LabeledContent("Photos without a caption", value: capability("thread.attachments.image_only"))
                LabeledContent("Files", value: capability("project.files"))
                LabeledContent("Terminal viewing", value: capability("terminal.list"))
                LabeledContent("Terminal input", value: capability("terminal.input"))
                LabeledContent("Debugger", value: capability("debugger.snapshot"))
                LabeledContent("Clipboard read", value: capability("clipboard.read"))
                LabeledContent("Clipboard write", value: capability("clipboard.write"))
                Text("Change remote access permissions in desktop Zed.").font(.caption).foregroundStyle(ZLTheme.muted)
            }
        }.zlGroupedList().navigationTitle("Diagnostics").navigationBarTitleDisplayMode(.inline)
            .task(id: checkKey) {
                checkedAt = nil
                checking = false
                gateway = "Checking…"
                desktop = "Checking…"
                guard scenePhase == .active, session.profile != nil, !session.demoPreview else { return }
                while !Task.isCancelled {
                    await checkRoute()
                    do { try await Task.sleep(for: .seconds(12)) } catch { return }
                }
            }
    }
}

private struct SettingsHelpView: View {
    var body: some View {
        List {
            Section("App") {
                LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Unavailable")
                LabeledContent("Build", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "Unavailable")
            }
            Section("Documentation") {
                Link("Setup & pairing", destination: URL(string: "https://github.com/tjnull/zedlink/blob/main/wiki/Pairing-and-First-Run.md")!)
                Link("Security & access", destination: URL(string: "https://github.com/tjnull/zedlink/blob/main/wiki/Security.md")!)
                Link("License", destination: URL(string: "https://github.com/tjnull/zedlink/blob/main/LICENSE")!)
            }
        }.zlGroupedList().navigationTitle("Help & about").navigationBarTitleDisplayMode(.inline)
    }
}
