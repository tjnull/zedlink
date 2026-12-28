import SwiftUI

@main @MainActor struct ZedLinkApp: App {
    @UIApplicationDelegateAdaptor(ZedLinkAPNsDelegate.self) private var pushDelegate
    init() { ApprovalNotifications.shared.configure() }
    @StateObject private var lock = DeviceLock()
    @StateObject private var library = SessionLibrary()
    @StateObject private var profiles = ProfileStore()
    @StateObject private var session = SessionManager()
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("zedlink.appearance") private var appearance = "dark"
    @State private var selectedTab = 0
    @State private var sessionsPath: [String] = []
    @State private var connectionDraft = ConnectionDraft()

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
            }
            .tabItem { Label("Benchmarks", systemImage: "gauge.with.dots.needle.67percent") }.tag(4)
            ConnectionsView(draft: $connectionDraft)
                .tabItem { Label("Connections", systemImage: "link") }.tag(1)
            SettingsView().environmentObject(lock)
                .tabItem { Label("Settings", systemImage: "gearshape") }.tag(2)
        }
        #if DEBUG
        .sheet(isPresented: .constant(ProcessInfo.processInfo.arguments.contains("--zedlink-terminal-demo"))) {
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
