import SwiftUI
import WidgetKit

@main @MainActor struct ZedLinkApp: App {
    @UIApplicationDelegateAdaptor(ZedLinkAPNsDelegate.self) private var pushDelegate
    init() { ApprovalNotifications.shared.configure() }
    @StateObject private var lock = DeviceLock()
    @ObservedObject private var progress = LockScreenProgress.shared
    @StateObject private var library = SessionLibrary()
    @StateObject private var profiles = ProfileStore()
    @StateObject private var session = SessionManager()
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("zedlink.appearance") private var appearance = "dark"
    @AppStorage("zedlink.watchSummary") private var shareWatchSummary = false
    @AppStorage("zedlink.voiceSummary") private var voiceSummary = false
    @State private var selectedTab = 0
    @ObservedObject private var launch = WorkspaceLaunch.shared
    @State private var sessionsPath: [String] = []
    @State private var connectionDraft = ConnectionDraft()

    private var hardwareTask: [String] {
        guard scenePhase == .active, !lock.locked, session.state == .live,
              selectedTab == 4 || session.benchmarkRun != nil else { return [] }
        return session.operationScope + [session.benchmarkRun?.id.uuidString ?? "preview"]
    }

    private var preferredColorScheme: ColorScheme? {
        switch appearance {
        case "light": .light
        case "system": nil
        default: .dark
        }
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if lock.locked {
                    LockedScreen(lock: lock)
                } else {
                    workspace
                }
            }
            .preferredColorScheme(preferredColorScheme)
            .task(id: hardwareTask) {
                if !hardwareTask.isEmpty { await session.sampleHardware() }
            }
            .task(id: scenePhase == .active && !lock.locked && !progress.follows.isEmpty) {
                guard scenePhase == .active, !lock.locked else { return }
                while !Task.isCancelled && !progress.follows.isEmpty {
                    await progress.refreshFollowed()
                    do { try await Task.sleep(for: .seconds(8)) } catch { return }
                }
            }
            .task(id: [String(shareWatchSummary), String(voiceSummary), String(lock.locked), String(scenePhase == .active),
                        session.state == .live ? "live" : "offline"] + session.operationScope) {
                if !shareWatchSummary && WatchRelay.shared.report.connected { WatchRelay.shared.publish(.unavailable) }
                if !voiceSummary || lock.locked || session.state != .live || session.demoPreview {
                    updateSummary(nil)
                }
                guard shareWatchSummary || voiceSummary, !lock.locked, session.state == .live, !session.demoPreview else {
                    if !session.demoPreview { WatchRelay.shared.publish(.unavailable) }
                    return
                }
                guard scenePhase == .active else { return }
                while !Task.isCancelled {
                    let snapshot = await session.watchSnapshot()
                    guard !Task.isCancelled, !lock.locked, scenePhase == .active else { return }
                    if shareWatchSummary { WatchRelay.shared.publish(snapshot) }
                    if voiceSummary {
                        updateSummary(snapshot.connected ? AgentSummary(sampled: snapshot.sampled,
                            running: snapshot.running, attention: snapshot.attention) : nil)
                    }
                    do { try await Task.sleep(for: .seconds(25)) } catch { return }
                }
            }
            .onContinueUserActivity(WorkspaceDestination.activityType) { activity in
                guard let route = activity.userInfo?["route"] as? String, let url = URL(string: route),
                      let destination = WorkspaceDestination(route: url) else { return }
                launch.destination = destination
            }
            .onOpenURL { url in
                guard let destination = WorkspaceDestination(route: url) else { return }
                launch.destination = destination
            }
            .onChange(of: launch.destination, initial: true) { _, _ in openShortcut() }
            .onChange(of: lock.locked) { _, _ in openShortcut() }
            .onChange(of: scenePhase) { _, phase in
                lock.phaseChanged(phase)
                if phase == .active, !lock.locked, session.profile != nil, !session.demoPreview {
                    session.enterForeground()
                    Task {
                        await ApprovalNotifications.shared.refreshStatus()
                        await session.refresh()
                        if session.state == .live { await session.syncAPNs() }
                    }
                } else if phase != .active {
                    Task { await session.persistConversation() }
                    if phase == .background { session.enterBackground() }
                }
            }
        }
    }

    private func updateSummary(_ summary: AgentSummary?) {
        guard let defaults = UserDefaults(suiteName: AgentSummary.suite) else { return }
        let old = AgentSummary.read()
        if let summary, let data = try? JSONEncoder().encode(summary) {
            defaults.set(data, forKey: AgentSummary.kind)
        } else {
            defaults.removeObject(forKey: AgentSummary.kind)
        }
        if old?.running != summary?.running || old?.attention != summary?.attention || summary == nil {
            WidgetCenter.shared.reloadTimelines(ofKind: AgentSummary.kind)
        }
    }

    private func openShortcut() {
        guard !lock.locked, let destination = launch.destination else { return }
        launch.destination = nil
        if destination == .sessions { sessionsPath = [] }
        selectedTab = destination.rawValue
    }

    private var workspace: some View {
        TabView(selection: $selectedTab) {
            SessionsView(navigationPath: $sessionsPath, selectedTab: $selectedTab)
                .tabItem { Label("Sessions", systemImage: "bubble.left.and.bubble.right") }.tag(0)
            SessionsView(navigationPath: $sessionsPath, selectedTab: $selectedTab, activityOnly: true)
                .tabItem { Label("Activity", systemImage: "bell") }.tag(3)
                .badge(session.unreadNotices.count)
            NavigationStack {
                BenchmarkView {
                    if let id = session.selectedThreadID { sessionsPath = [id] }
                    selectedTab = 0
                }.navigationTitle("Benchmarks")
                .onChange(of: session.selectedThreadID) { _, _ in
                    if selectedTab == 4 { sessionsPath = [] }
                }
            }
            .tabItem { Label("Benchmarks", systemImage: "gauge.with.dots.needle.67percent") }.tag(4)
            ConnectionsView(draft: $connectionDraft)
                .tabItem { Label("Connections", systemImage: "link") }.tag(1)
            SettingsView().environmentObject(lock)
                .tabItem { Label("Settings", systemImage: "gearshape") }.tag(2)
        }
        #if DEBUG
        .fullScreenCover(isPresented: .constant(ProcessInfo.processInfo.arguments.contains("--zedlink-terminal-demo"))) {
            NativeTerminalScreen().environmentObject(session)
        }
        .sheet(isPresented: .constant(ProcessInfo.processInfo.arguments.contains("--zedlink-model-demo"))) {
            ModelPickerDemo()
        }
        .sheet(isPresented: .constant(ProcessInfo.processInfo.arguments.contains("--zedlink-image-demo"))) {
            VStack {
                Text("DEMO PREVIEW · Sample image, no live connection")
                ImageGrid(images: RemoteImage.entries(["1"], index: 0, scope: session.operationScope))
            }.padding()
        }
        #endif
        .environmentObject(profiles)
        .environmentObject(session)
        .environmentObject(library)
        .preferredColorScheme(preferredColorScheme)
        .tint(ZLTheme.focus)
        .toolbarBackground(ZLTheme.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .onChange(of: session.targetID) { previous, current in
            if previous != nil && previous != current && selectedTab == 1 { sessionsPath = [] }
        }
        .onChange(of: session.profile?.id) { previous, current in
            if previous != nil && previous != current && selectedTab == 1 { sessionsPath = [] }
        }
        .onChange(of: session.notificationThreadID) { _, id in
            if let id { selectedTab = 0; sessionsPath = [id] }
        }
        .userActivity(WorkspaceDestination.activityType, isActive: !session.demoPreview && WorkspaceDestination(rawValue: selectedTab) != nil) { activity in
            guard let destination = WorkspaceDestination(rawValue: selectedTab) else { return }
            activity.title = destination.title
            activity.persistentIdentifier = destination.route
            activity.userInfo = ["route": destination.route]
            activity.requiredUserInfoKeys = ["route"]
            activity.isEligibleForSearch = true
            activity.isEligibleForHandoff = false
            activity.isEligibleForPublicIndexing = false
        }
        .onChange(of: selectedTab) { _, _ in dismissZedLinkKeyboard() }
        .onChange(of: session.showConnections) { _, requested in
            if requested { sessionsPath = []; selectedTab = 1; session.showConnections = false }
        }
        .task {
            #if DEBUG
            if Bundle.main.object(forInfoDictionaryKey: "ZedLinkSessionPreview") as? Bool == true ||
                ProcessInfo.processInfo.arguments.contains("--zedlink-demo") ||
                ProcessInfo.processInfo.arguments.contains("--zedlink-model-demo") ||
                ProcessInfo.processInfo.arguments.contains("--zedlink-terminal-demo") ||
                ProcessInfo.processInfo.arguments.contains("--zedlink-image-demo") {
                session.loadDemoPreview()
                return
            }
            #endif
            ApprovalNotifications.shared.configure()
            await ApprovalNotifications.shared.refreshStatus()
            guard !Task.isCancelled, !lock.locked else { return }
            ApprovalNotifications.shared.onRemoteToken = {
                Task {
                    guard !lock.locked else { return }
                    await session.syncAPNs()
                    await profiles.syncMonitoredAlerts(excluding: session.profile?.gatewayID)
                }
            }
            session.enterForeground()
            if session.profile == nil, let profile = profiles.preferredProfile {
                await session.connect(profile)
                if session.state == .live { profiles.markUsed(profile) }
            } else if session.state == .stale {
                await session.refresh()
                if session.state == .live { await session.syncAPNs() }
            }
            guard !Task.isCancelled, !lock.locked else { return }
            // Install only after initial profile restoration; earlier responses are queued.
            ApprovalNotifications.shared.handler = { data, action in
                selectedTab = 0
                if (data["type"] == "push" || data["type"] == "reminder"), let gateway = data["gateway"],
                   gateway.caseInsensitiveCompare(session.profile?.gatewayID ?? "") != .orderedSame {
                    await session.openMachineAlert(data, routes: profiles.monitoredRoutes)
                } else {
                    await session.handleApprovalNotification(data, action: action)
                }
            }
        }
    }
}
