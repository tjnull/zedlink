import AVFoundation
import SwiftUI
import CoreText
import UIKit
import VisionKit
import PhotosUI
import UniformTypeIdentifiers

enum ConversationLayout {
    static func sidebarWidth(available: CGFloat, compactHeight: Bool, accessibilityText: Bool) -> CGFloat? {
        guard !compactHeight, !accessibilityText, available >= 740 else { return nil }
        return min(360, max(296, (available * 0.37).rounded()))
    }
}

struct SessionsView: View {
    @EnvironmentObject private var session: SessionManager
    @EnvironmentObject private var library: SessionLibrary
    @State private var search = ""
    @State private var searching = false
    @FocusState private var searchFocused: Bool
    @State private var filter = SessionFilter.current
    @State private var showingNewSession = false
    @State private var activitySearch = ""
    @AppStorage("zedlink.compactSessions") private var compact = false
    private enum Order: String, CaseIterable {
        case latest = "Latest activity", recent = "Recently opened", project = "By project", status = "By status"
    }
    @AppStorage("zedlink.sessionOrder") private var order: Order =
        UserDefaults.standard.bool(forKey: "zedlink.groupWorkspaces") ? .project : .latest
    @State private var projectID: String?
    @State private var deleting: SessionItem?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var verticalSize
    @State private var sidebarShared = false
    @State private var sideTool: WorkspaceSideTool?
    private var scopedProject: ZedTarget? {
        session.targets.first { $0.id == projectID }
    }
    @State private var collapsed: Set<String> = []
    @State private var showWorkspaces = false
    @State private var showHome = false
    @State private var dashboardAction: SessionDashboard.Action?
    @State private var openingInboxItem = false
    @Binding var navigationPath: [String]
    @Binding var selectedTab: Int
    var activityOnly = false
    private struct SessionItem: Identifiable {
        let id: String
        let thread: NativeThread
        let workspace: String
        let remoteTarget: ZedTarget?
        let live: Bool
    }

    private var currentTarget: ZedTarget? {
        session.targets.first { $0.id == session.targetID }
    }

    private var canCreateSession: Bool {
        session.state == .live && !session.readOnly && session.capabilities.contains("thread.create")
    }

    private var allSessions: [SessionItem] {
        let gateway = session.profile?.gatewayID ?? ""
        let exposed = Set(session.threads.map(\.id))
        let targetMatches = session.demoPreview || (currentTarget?.available == true &&
            currentTarget?.instanceID == session.instanceID && currentTarget?.epoch == session.epoch)
        // A recovered window can be opened from discovery before the saved session resumes.
        let recovered = session.state != .live && currentTarget?.hasLiveIdentity == true && currentTarget?.sessions != nil
        let discovered = recovered ? Set(currentTarget?.sessions?.map(\.id) ?? []) : Set<String>()
        let current = session.visibleThreads.filter { !discovered.contains($0.id) }.map { thread in
            SessionItem(
                id: SessionLibrary.key(profile: gateway, target: session.targetID ?? "", thread: thread.id),
                thread: thread, workspace: currentTarget?.displayName(in: session.targets) ?? "Workspace",
                remoteTarget: nil, live: session.state == .live && targetMatches && exposed.contains(thread.id)
            )
        }
        let shared = session.targets.filter { ($0.id != session.targetID || recovered) && $0.available }.flatMap { target in
            (target.sessions ?? []).map { thread in
                SessionItem(
                    id: SessionLibrary.key(profile: gateway, target: target.id, thread: thread.id),
                    thread: thread, workspace: target.displayName(in: session.targets),
                    remoteTarget: target, live: target.hasLiveIdentity && session.state != .connecting
                )
            }
        }
        return current + shared
    }

    private var attention: [SessionItem] {
        allSessions.filter { $0.live && !library.removed.contains($0.id) && SessionActivity($0.thread).attention }
            .sorted { ($0.thread.lastActivity ?? .distantPast) > ($1.thread.lastActivity ?? .distantPast) }
    }

    private var matchingSessions: [SessionItem] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let scope = scopedProject?.id
        let ranks = Dictionary(library.recent.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
        return allSessions.filter { item in
            if let scope, (item.remoteTarget?.id ?? session.targetID) != scope { return false }
            let thread = item.thread
            let text = [item.workspace, thread.title, thread.agentName, thread.id].joined(separator: " ")
            guard query.isEmpty || text.localizedCaseInsensitiveContains(query) else { return false }
            if filter == .removed { return item.live && library.removed.contains(item.id) }
            if library.removed.contains(item.id) { return false }
            if filter == .current, item.live, !library.archived.contains(item.id),
               session.hasDraftFiles(thread.id, in: item.remoteTarget) { return true }
            return filter.includes(thread, live: item.live, archived: library.archived.contains(item.id),
                                   pinned: library.pins.contains(item.id), updated: library.updated.contains(item.id),
                                   saved: !item.live && item.remoteTarget == nil && session.cachedConversation(thread.id) != nil)
        }.sorted { left, right in
            if filter == .current {
                let a = SessionActivity(left.thread).priority
                let b = SessionActivity(right.thread).priority
                if a != b { return a < b }
            }
            if order == .recent, ranks[left.id] != ranks[right.id] {
                return (ranks[left.id] ?? Int.max) < (ranks[right.id] ?? Int.max)
            }
            let leftTime = left.thread.lastActivity ?? .distantPast
            let rightTime = right.thread.lastActivity ?? .distantPast
            if leftTime != rightTime { return leftTime > rightTime }
            let titleOrder = left.thread.title.localizedStandardCompare(right.thread.title)
            if titleOrder != .orderedSame { return titleOrder == .orderedAscending }
            return left.id < right.id
        }
    }

    private func sessionSection(_ item: SessionItem) -> String {
        if item.live {
            let activity = SessionActivity(item.thread)
            if activity.attention || activity.running { return activity.group }
        }
        if library.pins.contains(item.id) { return "Pinned" }
        return "Other sessions"
    }

    var body: some View {
        if activityOnly { activityInbox } else { sessions }
    }

    private var sessions: some View {
        NavigationStack(path: $navigationPath) {
            sessionList.background(ZLTheme.background).scrollDismissesKeyboard(.interactively)
                .safeAreaInset(edge: .top, spacing: 0) {
                    if searching { sessionSearch }
                }
                .toolbar(.visible, for: .navigationBar).navigationTitle("Sessions").navigationBarTitleDisplayMode(.large)
                .toolbar {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button { showHome = true } label: {
                            Image(systemName: "house")
                        }.accessibilityLabel("Dashboard").accessibilityIdentifier("session-dashboard")
                        .keyboardShortcut("k", modifiers: .command)
                        Button { searching = true; searchFocused = true } label: {
                            Image(systemName: "magnifyingglass")
                        }.accessibilityLabel("Search sessions").accessibilityIdentifier("session-search")
                        if canCreateSession {
                            Button {
                                searchFocused = false
                                dismissZedLinkKeyboard()
                                showingNewSession = true
                            } label: { Image(systemName: "square.and.pencil") }
                            .accessibilityLabel("New session").accessibilityIdentifier("new-session")
                        }
                    }
                }
                .sheet(isPresented: $showingNewSession) {
                    NewSessionView { id in
                        filter = .current
                        searching = false
                        projectID = nil
                        search = ""
                        collapsed.removeAll()
                        navigationPath = [id]
                    }
                }
                .sheet(isPresented: $showWorkspaces) { WorkspaceOverview() }
                .sheet(isPresented: $showHome, onDismiss: {
                    guard let action = dashboardAction else { return }
                    dashboardAction = nil
                    switch action {
                    case .newSession: showingNewSession = true
                    case .activity: selectedTab = 3
                    case .connections: selectedTab = 1
                    case .projects: showWorkspaces = true
                    }
                }) {
                    SessionDashboard(canCreate: canCreateSession) { action in
                        dashboardAction = action
                        showHome = false
                    }
                }
                .navigationDestination(for: String.self) { thread in
                    conversationDestination(thread)
                }
                .onChange(of: session.profile?.gatewayID) { _, _ in projectID = nil }
                .onChange(of: activeProject, initial: true) { _, key in
                    if let key { library.visited(key.id, gateway: key.gateway) }
                }
                .onChange(of: filter) { _, _ in collapsed.removeAll() }
                .onChange(of: order) { _, _ in collapsed.removeAll() }
                .onChange(of: session.threads, initial: true) { _, threads in
                    library.observe(threads, profile: session.profile?.gatewayID ?? "", target: session.targetID ?? "", selected: navigationPath.last)
                }
                .onChange(of: session.targets, initial: true) { _, targets in
                    for target in targets where target.id != session.targetID {
                        library.observe(target.sessions ?? [], profile: session.profile?.gatewayID ?? "", target: target.id, selected: nil)
                    }
                }
                .onChange(of: session.notificationThreadID) { _, thread in
                    if let thread {
                        dismissZedLinkKeyboard()
                        showingNewSession = false
                        showWorkspaces = false
                        showHome = false
                        selectedTab = 0
                        navigationPath = [thread]
                        session.notificationThreadID = nil
                    }
                }
                .refreshable { await session.refresh() }
        }
        .alert("Delete from this iPhone?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { item in
            Button("Delete from iPhone", role: .destructive) {
                guard let target = item.remoteTarget?.id ?? session.targetID,
                      session.deleteLocalSession(key: item.id, target: target, thread: item.thread.id, library: library) else { return }
                if session.targetID == target, navigationPath.last == item.thread.id { navigationPath = [] }
            }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text("“\(item.thread.title)” will lose its saved copy, draft and pin here. Desktop Zed and any running work continue. You can add a shared session back from Removed.")
        }
    }

    private func conversationDestination(_ thread: String) -> some View {
        GeometryReader { window in
            let wide = window.size.width >= 840 && verticalSize != .compact && !typeSize.isAccessibilitySize
            HStack(spacing: 0) {
                if (!wide || sideTool == nil), let width = ConversationLayout.sidebarWidth(available: window.size.width,
                    compactHeight: verticalSize == .compact, accessibilityText: typeSize.isAccessibilitySize) {
                    sessionSidebar(thread).frame(width: width)
                    Divider()
                }
                // Keep the conversation at the same structural position across a fold.
                ConversationView(threadID: thread, wide: wide, sideTool: $sideTool, showSession: { navigationPath = [$0] }) { step in
                    let ids = matchingSessions.filter { $0.live && $0.remoteTarget == nil }.map { $0.thread.id }
                    guard !session.demoPreview, let index = ids.firstIndex(of: thread), ids.indices.contains(index + step),
                          session.state == .live, session.pending == nil else { return }
                    navigationPath = [ids[index + step]]
                }
                .id(SessionLibrary.key(profile: session.profile?.gatewayID ?? "",
                                       target: session.targetID ?? "", thread: thread))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if wide, let tool = sideTool, session.selectedThreadID == thread {
                    Divider()
                    WorkspaceSidePanel(tool: tool, selection: $sideTool)
                        .id(session.operationScope)
                        .frame(width: floor(window.size.width * 0.48))
                }
            }
            .onChange(of: wide) { _, expanded in if !expanded { sideTool = nil } }
        }
        .onDisappear { sideTool = nil }
        .background(ZLTheme.background)
    }

    private func sessionSidebar(_ selected: String) -> some View {
        let items = allSessions.filter { item in
            guard item.live, item.remoteTarget == nil, !library.removed.contains(item.id),
                  !library.archived.contains(item.id) else { return false }
            return sidebarShared || item.thread.id == selected || item.thread.desktopSelected ||
                SessionActivity(item.thread).inProgress || session.hasDraftFiles(item.thread.id)
        }
        return VStack(alignment: .leading, spacing: 8) {
            Text(currentTarget?.displayName(in: session.targets) ?? "Sessions")
                .font(.headline).lineLimit(2).padding(.horizontal).padding(.top, 12)
            Picker("Sessions", selection: $sidebarShared) {
                Text("Current").tag(false)
                Text("Shared").tag(true)
            }.pickerStyle(.segmented).padding(.horizontal)
            List {
                if items.isEmpty { Text("No matching sessions").foregroundStyle(.secondary) }
                ForEach(items) { item in
                    sessionRow(item)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(item.thread.id == selected ? ZLTheme.focus.opacity(0.12) : ZLTheme.background)
                        .accessibilityAddTraits(item.thread.id == selected ? .isSelected : [])
                        .swipeActions(edge: .leading) { archiveAction(item) }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) { deleteAction(item) }
                        .contextMenu { archiveAction(item); deleteAction(item) }
                }
            }
            .listStyle(.plain).scrollContentBackground(.hidden)
        }
        .accessibilityIdentifier("session-sidebar")
    }

    private var sessionSearch: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(ZLTheme.muted)
                TextField("Search sessions", text: $search)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    .focused($searchFocused).submitLabel(.search)
                    .onSubmit { searchFocused = false }
                    .accessibilityIdentifier("session-query")
            }
            .padding(.horizontal, 12).frame(minHeight: 44)
            .background(ZLTheme.raised, in: RoundedRectangle(cornerRadius: 13))
            Button("Cancel") {
                search = ""
                searching = false
                searchFocused = false
            }.frame(minHeight: 44)
        }
        .padding(.horizontal, 16).padding(.vertical, 6).background(ZLTheme.background)
        .onAppear { searchFocused = true }
    }

    private var sessionList: some View {
        let rows = matchingSessions
        let grouped = Dictionary(grouping: rows) { item -> String in
            switch order {
            case .project: return item.remoteTarget?.id ?? session.targetID ?? ""
            case .status: return sessionSection(item)
            default: return order.rawValue
            }
        }
        let sections: [String]
        switch order {
        case .project:
            sections = grouped.keys.sorted {
                let a = grouped[$0]?.first?.workspace ?? $0
                let b = grouped[$1]?.first?.workspace ?? $1
                return a.localizedStandardCompare(b) == .orderedAscending
            }
        case .status: sections = ["Needs attention", "Running", "Pinned", "Other sessions"]
        default: sections = [order.rawValue]
        }
        return List {
            VStack(alignment: .leading, spacing: 0) {
                if session.profile != nil { connectionHeader }
                ForEach(session.otherReceipts, id: \.id) { receipt in
                    if let original = session.threads.first(where: { $0.id == receipt.threadID }) {
                        Button { navigationPath = [original.id] } label: {
                            Label("Review delivery in " + original.title, systemImage: "exclamationmark.circle")
                                .lineLimit(2).frame(minHeight: 44)
                        }.padding(.horizontal, 16)
                    }
                }
                if let pending = session.pending {
                    if let original = session.threads.first(where: { $0.id == pending.threadID }) {
                        Button {
                            navigationPath = [original.id]
                        } label: {
                            Label(session.sending ? "Sending in " + original.title : "Review delivery in " + original.title,
                                  systemImage: session.sending ? "paperplane" : "exclamationmark.circle")
                                .font(.subheadline).lineLimit(2).frame(minHeight: 44)
                        }.padding(.horizontal, 16)
                    } else {
                        DeliveryReview().padding(.horizontal, 16)
                    }
                }
                if session.readOnly { Text("View-only device").font(.caption).padding(.horizontal, 16) }
                if session.demoPreview { Text("DEMO PREVIEW · Sample sessions, no live connection").font(.caption).foregroundStyle(ZLTheme.warning).padding(.horizontal, 16).padding(.vertical, 8) }
                if !session.issue.isEmpty { SessionIssueBanner() }
                if !session.noticeInboxIssue.isEmpty {
                    Text(session.noticeInboxIssue).font(.footnote).foregroundStyle(ZLTheme.warning).padding(.horizontal)
                }
                if !session.overviewIssue.isEmpty {
                    Text(session.overviewIssue).font(.footnote).foregroundStyle(ZLTheme.warning).padding(.horizontal)
                }
                if session.profile != nil {
                    filterBar.padding(.bottom, 5)
                    Hairline()
                }
                if rows.isEmpty { emptyState }
            }.buttonStyle(.borderless).listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(ZLTheme.background)
            ForEach(sections, id: \.self) { key in
                if let items = grouped[key] {
                    sessionGroup(key, items: items)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    @ViewBuilder private func sessionGroup(_ key: String, items: [SessionItem]) -> some View {
        let label = order == .project ? (items.first?.workspace ?? key) : key
        let closed = collapsed.contains(key) && search.isEmpty
        if order == .project || order == .status {
            Button {
                if closed { collapsed.remove(key) } else { collapsed.insert(key) }
            } label: {
                HStack {
                    SectionLabel(label)
                    Text("\(items.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Spacer()
                    Image(systemName: closed ? "chevron.right" : "chevron.down").font(.caption)
                }.padding(.horizontal).frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(!search.isEmpty).accessibilityAddTraits(.isHeader)
            .listRowInsets(EdgeInsets()).listRowBackground(ZLTheme.background).listRowSeparator(.hidden)
        }
        if !closed {
            ForEach(items) { item in
                if library.removed.contains(item.id) {
                    Button {
                        library.restore(item.id)
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(item.thread.title).foregroundStyle(ZLTheme.ink)
                                Text(item.workspace).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("Restore")
                        }.frame(minHeight: 44)
                    }.listRowBackground(ZLTheme.background)
                } else {
                    sessionRow(item)
                    .listRowInsets(EdgeInsets()).listRowBackground(ZLTheme.background)
                    .swipeActions(edge: .leading) {
                        archiveAction(item)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        deleteAction(item)
                        if let prefs = session.alertPreferences, let target = item.remoteTarget?.id ?? session.targetID {
                            let key = [target, "thread", item.thread.id]
                            Button(prefs.muted.contains(key) ? "Unmute" : "Mute", systemImage: "bell.slash") {
                                var next = prefs
                                next.toggle(key)
                                Task { await session.updateAlerts(preferences: next) }
                            }.tint(.orange).disabled(session.updatingAlerts)
                        }
                    }
                    .contextMenu {
                        archiveAction(item)
                        deleteAction(item)
                    }
                }
            }
        }
    }

    private func archiveAction(_ item: SessionItem) -> some View {
        let archived = library.archived.contains(item.id)
        return Button(archived ? "Restore" : "Archive", systemImage: archived ? "tray.and.arrow.up" : "archivebox") {
            library.toggleArchive(item.id)
        }.tint(.indigo)
    }

    private func deleteAction(_ item: SessionItem) -> some View {
        Button("Delete", systemImage: "trash") { deleting = item }.tint(.red)
    }

    private func sessionRow(_ item: SessionItem) -> some View {
        let pinned = library.pins.contains(item.id)
        let row = SessionRow(thread: item.thread, workspace: item.workspace, live: item.live,
                             updated: library.updated.contains(item.id), compact: compact,
                             draftFiles: item.live && session.hasDraftFiles(item.thread.id, in: item.remoteTarget),
                             openedAt: order == .recent ? library.openedAt[item.id] : nil)
        return HStack(spacing: 0) {
            if let target = item.remoteTarget {
                Button {
                    dismissZedLinkKeyboard()
                    Task {
                        if await session.openShared(item.thread, in: target) {
                            library.opened(item.id)
                            navigationPath = [item.thread.id]
                        }
                    }
                } label: { row }
                .buttonStyle(.plain)
                .disabled(!item.live || session.demoPreview)
                .accessibilityIdentifier("shared-thread-" + target.id + "-" + item.thread.id)
            } else {
                Button {
                    dismissZedLinkKeyboard()
                    library.opened(item.id)
                    navigationPath = [item.thread.id]
                } label: { row }
                .buttonStyle(.plain)
                .accessibilityIdentifier("thread-" + item.thread.id)
                .disabled(session.demoPreview && !["demo-docs", "demo-nav"].contains(item.thread.id))
            }
            Button { library.toggle(item.id) } label: {
                Image(systemName: pinned ? "pin.fill" : "pin").font(.subheadline)
                    .foregroundStyle(pinned ? ZLTheme.focus : ZLTheme.muted)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(pinned ? "Unpin session" : "Pin session")
            .accessibilityIdentifier(item.remoteTarget.map { "pin-" + $0.id + "-" + item.thread.id } ?? "pin-" + item.thread.id)
        }.padding(.trailing, 6).overlay(alignment: .bottom) { Hairline().padding(.leading, 62) }
    }

    private var filteredAlerts: [AgentNotice] {
        session.noticeInbox.filter { notice in
            let item = allSessions.first { ($0.remoteTarget?.id ?? session.targetID) == notice.target && $0.thread.id == notice.thread }
            let text = [item?.workspace, item?.thread.title, item?.thread.agentName, notice.kind.title]
                .compactMap { $0 }.joined(separator: " ")
            return activitySearch.isEmpty || text.localizedCaseInsensitiveContains(activitySearch)
        }
    }

    private var workingSessions: [SessionItem] {
        allSessions.filter { $0.live && !library.removed.contains($0.id) && SessionActivity($0.thread).running }
    }

    private var activityInbox: some View {
        NavigationStack {
            List {
                if session.demoPreview { Text("DEMO PREVIEW · Sample alerts").font(.caption).foregroundStyle(ZLTheme.warning) }
                ActivityOverview(running: workingSessions.count, attention: attention.count)
                    .listRowBackground(ZLTheme.surface)
                if let prefs = session.alertPreferences {
                    NavigationLink("Alert preferences") {
                        AlertPreferencesView(preferences: prefs).id(session.profile?.id)
                    }
                    if session.pushFailures > 0 {
                        Text("Failed push attempts since gateway start: \(session.pushFailures)").font(.footnote)
                    }
                }
                Section("Needs attention") {
                    if !session.issue.isEmpty {
                        Text(session.issue).font(.footnote).foregroundStyle(ZLTheme.warning)
                    }
                    if attention.isEmpty {
                        Text(session.state == .live ? "No pending requests in available sessions" : "Reconnect to check current sessions")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(attention.filter { item in
                        activitySearch.isEmpty || [item.thread.title, item.workspace, item.thread.agentName, SessionActivity(item.thread).rawValue]
                            .joined(separator: " ").localizedCaseInsensitiveContains(activitySearch)
                    }) { item in
                        Button {
                            openFromInbox(thread: item.thread.id) {
                                if let target = item.remoteTarget { return await session.openShared(item.thread, in: target) }
                                return await session.openCurrentAttention(item.thread.id)
                            }
                        } label: {
                            inboxLabel(title: item.thread.title, subtitle: item.workspace + " · " + item.thread.agentName,
                                       status: SessionActivity(item.thread).rawValue, symbol: "exclamationmark.circle")
                        }
                        .disabled(openingInboxItem || session.demoPreview)
                        .accessibilityIdentifier("inbox-attention-" + item.thread.id)
                    }
                }
                let active = workingSessions.filter {
                    activitySearch.isEmpty || [$0.workspace, $0.thread.agentName, $0.thread.title]
                        .joined(separator: " ").localizedCaseInsensitiveContains(activitySearch)
                }
                if !active.isEmpty {
                    Section("In progress") {
                        ForEach(active) { item in
                            Button {
                                openFromInbox(thread: item.thread.id) {
                                    if let target = item.remoteTarget { return await session.openShared(item.thread, in: target) }
                                    return await session.openCurrentAttention(item.thread.id)
                                }
                            } label: {
                                inboxLabel(title: item.thread.title, subtitle: item.workspace + " · " + item.thread.agentName,
                                    status: SessionActivity(item.thread).rawValue, symbol: "waveform", date: item.thread.lastActivity)
                            }.disabled(openingInboxItem || session.demoPreview)
                        }
                    }
                }
                Section("Recent alerts") {
                    if !session.noticeInboxIssue.isEmpty {
                        Text(session.noticeInboxIssue).font(.footnote).foregroundStyle(.secondary)
                    } else if session.noticeInbox.isEmpty {
                        Text("No recent alerts").foregroundStyle(.secondary)
                    }
                    if session.alertPreferences != nil && !session.unreadNotices.isEmpty {
                        Button("Mark all as read") {
                            let ids = session.unreadNotices.map(\.id)
                            Task { await session.updateAlerts(read: ids) }
                        }.disabled(session.updatingAlerts)
                    }
                    ForEach(filteredAlerts) { notice in
                        Button {
                            openFromInbox(thread: notice.thread) { await session.reviewNotice(notice) }
                        } label: {
                            let workspace = session.targets.first { $0.id == notice.target }
                            let rows = session.targetID == notice.target ? session.threads : (workspace?.sessions ?? [])
                            let sameEpoch = workspace?.instanceID == notice.instance && workspace?.epoch == notice.epoch
                            let thread = sameEpoch || session.demoPreview ? rows.first { $0.id == notice.thread } : nil
                            inboxLabel(title: thread?.title ?? notice.kind.title,
                                       subtitle: [workspace?.displayName(in: session.targets), thread?.agentName].compactMap { $0 }.joined(separator: " · "),
                                       status: thread == nil ? "" : notice.kind.title, symbol: notice.kind.symbol,
                                       date: notice.created, unread: !session.readNotices.contains(notice.id))
                        }
                        .disabled(openingInboxItem || session.demoPreview)
                        .accessibilityIdentifier("inbox-notice-" + notice.id)
                    }
                }
            }
            .zlGroupedList()
            .searchable(text: $activitySearch, prompt: "Search activity")
            .navigationTitle("Activity").navigationBarTitleDisplayMode(.large)
            .refreshable { await session.refresh() }
            .task { await session.refreshNoticeInbox() }
        }
    }

    private func inboxLabel(title: String, subtitle: String, status: String, symbol: String, date: Date? = nil, unread: Bool = false) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(unread ? .bold : .medium))
                if unread { Text("Unread").font(.caption.bold()).foregroundStyle(ZLTheme.focus) }
                if !subtitle.isEmpty { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
                if !status.isEmpty { Text(status).font(.caption).foregroundStyle(.secondary) }
                if let date { Text(date, style: .relative).font(.caption2).foregroundStyle(.secondary) }
            }
        } icon: {
            ZLGlyph(symbol: symbol, tint: unread ? ZLTheme.focus : ZLTheme.muted)
        }
        .frame(minHeight: 44)
    }

    private func openFromInbox(thread: String, open: @escaping @MainActor () async -> Bool) {
        openingInboxItem = true
        Task {
            defer { openingInboxItem = false }
            guard await open() else { return }
            selectedTab = 0
            navigationPath = [thread]
        }
    }

    private var projectFilter: some View {
        Menu {
            Button("All projects") { projectID = nil; collapsed.removeAll() }
            ForEach(session.targets) { target in
                Button {
                    projectID = target.id
                    collapsed.removeAll()
                } label: {
                    Text(target.displayName(in: session.targets))
                    if target.id == projectID { Image(systemName: "checkmark") }
                }
            }
        } label: {
            Image(systemName: scopedProject == nil ? "folder" : "folder.fill")
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }.accessibilityLabel("Filter by project").accessibilityIdentifier("session-project-filter")
    }

    private var filterBar: some View {
        let primary = SessionFilter.primary.contains(filter)
        return HStack(spacing: 4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    if !primary {
                        ZLChoice(title: filter.rawValue, selected: true)
                            .accessibilityAddTraits(.isSelected)
                    }
                    ForEach(SessionFilter.primary, id: \.self) { choice in
                        Button { filter = choice; dismissZedLinkKeyboard() } label: {
                            ZLChoice(title: choice.rawValue, selected: filter == choice)
                        }.buttonStyle(.plain)
                            .accessibilityAddTraits(filter == choice ? .isSelected : [])
                            .accessibilityIdentifier("session-filter-" + choice.rawValue)
                    }
                }
            }
            .id(primary ? "primary" : filter.rawValue)
            Menu {
                ForEach([SessionFilter.attention, .pinned, .updated, .saved, .archived, .removed], id: \.self) { choice in
                    Button {
                        filter = choice
                        dismissZedLinkKeyboard()
                    } label: {
                        Text(choice == .archived ? "Archived on this device" : choice.rawValue)
                        if filter == choice { Image(systemName: "checkmark") }
                    }
                }
                Divider()
                Picker("Sort sessions", selection: $order) {
                    ForEach(Order.allCases, id: \.self) { choice in Text(choice.rawValue).tag(choice) }
                }.accessibilityIdentifier("session-order")
                Toggle("Compact rows", isOn: $compact)
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .foregroundStyle(primary ? ZLTheme.muted : ZLTheme.focus)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("More filters and sorting")
            .accessibilityValue(filter.rawValue)
            .accessibilityIdentifier("session-filter-more")
        }.padding(.horizontal, 12)
    }

    private var emptyState: some View {
        let hasSessions = allSessions.contains { $0.live } || filter == .saved || filter == .archived
        return VStack(alignment: .leading, spacing: 8) {
            if hasSessions {
                if filter == .saved && search.isEmpty && projectID == nil {
                    Text("No offline copies in this workspace").font(.headline)
                } else if filter == .archived && search.isEmpty && projectID == nil {
                    Text("No archived sessions available").font(.headline)
                } else if filter == .current && search.isEmpty && projectID == nil {
                    Text("No current sessions").font(.headline)
                    Text("Select a shared thread in Zed or open Shared to continue another conversation.").font(.footnote)
                } else {
                    Text("No matching sessions").font(.headline)
                }
                Button("Show shared sessions") {
                    order = .latest
                    projectID = nil
                    collapsed.removeAll()
                    search = ""
                    searching = false
                    filter = .shared
                    dismissZedLinkKeyboard()
                }.buttonStyle(.bordered)
            } else if session.profile == nil {
                ZLGlyph(symbol: "desktopcomputer", size: 48)
                Text("Choose a connection").font(.title2.bold())
                Text("Pair this iPhone with your desktop to see shared conversations.").foregroundStyle(ZLTheme.muted)
                Button("Open Connections") { session.showConnections = true }
                    .buttonStyle(ZLPrimaryButtonStyle())
            } else if session.state != .live {
                Text("Sessions unavailable").font(.headline)
                Button("Reconnect") { Task { await session.refresh() } }
                    .buttonStyle(.bordered).disabled(session.state == .connecting || session.state == .reconnecting)
            } else {
                ZLGlyph(symbol: "bubble.left.and.bubble.right", size: 48)
                Text("No shared sessions").font(.title3.bold())
                Text(canCreateSession
                     ? "Tap the compose icon to start a session, or run /remote-control in an existing Zed conversation."
                     : "Run /remote-control in an existing desktop conversation.")
                    .font(.subheadline).foregroundStyle(ZLTheme.muted)
            }
        }.padding(20)
    }

    private struct ProjectKey: Equatable {
        let gateway: String
        let id: String
    }

    private func switchProject(_ id: String) {
        Task {
            await session.selectTarget(id)
            guard session.state == .live, session.targetID == id else { return }
            if projectID != nil { projectID = id }
            collapsed.removeAll()
        }
    }

    private var activeProject: ProjectKey? {
        guard session.state == .live, !session.demoPreview, let gateway = session.profile?.gatewayID,
              let target = session.targetID else { return nil }
        return ProjectKey(gateway: gateway, id: target)
    }

    @ViewBuilder private var connectionHeader: some View {
        let gateway = session.profile?.gatewayID ?? ""
        let projects = library.ranked(session.targets, gateway: gateway)
        let favorites = library.favoriteProjects[gateway] ?? []
        let recent = library.recentProjects[gateway] ?? []
        let shortcuts = projects.filter { $0.available && !$0.stale && $0.id != session.targetID &&
            (favorites.contains($0.id) || recent.contains($0.id)) }
        HStack(spacing: 8) {
            Menu {
                if let profile = session.profile {
                    Text(profile.name); Text(profile.endpoint)
                    ForEach(projects) { target in
                        let status = target.stale ? "Last known" : !target.available ? "Offline"
                            : target.id != session.targetID && target.sessions == nil ? "Session list unavailable" : "Live"
                        Button {
                            switchProject(target.id)
                        } label: {
                            Text((favorites.contains(target.id) ? "★ " : "") + target.displayName(in: session.targets) + " · " + status)
                            if target.id == session.targetID { Image(systemName: "checkmark") }
                        }.disabled(!target.available || target.stale || session.demoPreview || session.state == .connecting)
                    }
                }
                if let id = session.targetID, !session.demoPreview {
                    Button(favorites.contains(id) ? "Remove favorite" : "Favorite workspace",
                           systemImage: favorites.contains(id) ? "star.slash" : "star") {
                        library.toggleFavorite(id, gateway: gateway)
                    }
                }
                Button("Workspace overview", systemImage: "square.grid.2x2") { showWorkspaces = true }
                if !session.demoPreview { Button("Manage connections") { session.showConnections = true } }
            } label: {
                HStack(spacing: 10) {
                    ZLGlyph(symbol: "desktopcomputer")
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(currentTarget?.displayName(in: session.targets) ?? "Workspace")
                                .font(.subheadline.weight(.semibold)).lineLimit(1)
                            Image(systemName: "chevron.down").font(.caption2)
                        }
                        Text(session.desktopDescription ?? session.profile?.name ?? "Choose a connection")
                            .font(.caption).foregroundStyle(ZLTheme.muted).lineLimit(1)
                    }
                }.frame(minHeight: 44).foregroundStyle(ZLTheme.ink)
            }.accessibilityIdentifier("zed-target-picker")
            Spacer(minLength: 0)
            if !session.demoPreview { ConnectionStatusView(state: session.state) }
            if session.targets.count > 1 { projectFilter }
        }.buttonStyle(.borderless).padding(.horizontal, 12).padding(.vertical, 6)
            .background(ZLTheme.surface, in: RoundedRectangle(cornerRadius: 16))
            .padding(.horizontal, 12)
        if !shortcuts.isEmpty && !session.demoPreview && verticalSize != .compact {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(shortcuts) { target in
                        let favorite = favorites.contains(target.id)
                        Button {
                            switchProject(target.id)
                        } label: {
                            Label(target.displayName(in: session.targets), systemImage: favorite ? "star.fill" : "clock")
                                .font(.subheadline.weight(.medium)).padding(.horizontal, 12).padding(.vertical, 6)
                                .background(ZLTheme.focus.opacity(0.10), in: Capsule()).frame(minHeight: 44)
                        }.accessibilityHint(favorite ? "Switch to favorite workspace" : "Switch to recent workspace")
                    }
                }.padding(.horizontal, 16)
            }.disabled(session.state == .connecting)
        }
        if let scopedProject {
            Button { projectID = nil } label: {
                Label(scopedProject.displayName(in: session.targets), systemImage: "xmark.circle.fill")
                    .font(.subheadline).frame(minHeight: 44)
            }.padding(.horizontal).accessibilityHint("Clear project filter")
        }
    }
}

private struct ProjectSelectionButton<Label: View>: View {
    @Environment(\.dismissSearch) private var dismissSearch
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button {
            // Read dismissSearch inside the searchable list's environment.
            dismissSearch()
            action()
        } label: { label() }
    }
}

private struct SessionProjectPicker: View {
    @EnvironmentObject private var library: SessionLibrary
    private var gateway: String { session.profile?.gatewayID ?? "" }
    @EnvironmentObject private var session: SessionManager
    @State private var query = ""
    let selected: String?
    let choose: (String) -> Void

    private var matches: [ZedTarget] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return library.ranked(session.targets, gateway: gateway).filter {
            search.isEmpty || $0.label.localizedCaseInsensitiveContains(search) || $0.id.localizedCaseInsensitiveContains(search)
        }
    }

    var body: some View {
        List {
            if matches.isEmpty { ContentUnavailableView.search(text: query) }
            ForEach(matches) { project in
                let available = project.available && !project.stale
                let rows = project.id == session.targetID ? session.threads : project.sessions
                let favorite = library.favoriteProjects[gateway]?.contains(project.id) == true
                let recent = library.recentProjects[gateway]?.contains(project.id) == true
                HStack {
                    ProjectSelectionButton { choose(project.id) } label: {
                        HStack(spacing: 12) {
                            ZLGlyph(symbol: !available ? "wifi.slash" : recent ? "clock" : "folder",
                                    tint: available ? ZLTheme.focus : ZLTheme.muted)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(project.displayName(in: session.targets)).font(.headline).foregroundStyle(ZLTheme.ink)
                                if available, let rows {
                                    let running = rows.filter { SessionActivity($0).running }.count
                                    Text((recent && project.id != selected ? "Recent · " : "") + "\(rows.count) shared · \(running) running")
                                } else {
                                    Text(available ? "Available" : project.stale ? "Last known" : "Offline")
                                }
                            }.font(.caption).foregroundStyle(ZLTheme.muted)
                            Spacer()
                            if selected == project.id { Image(systemName: "checkmark") }
                        }.frame(minHeight: 50).contentShape(Rectangle())
                    }
                    .disabled(!available)
                    .accessibilityAddTraits(selected == project.id ? .isSelected : [])
                    .accessibilityIdentifier("choose-project-" + project.id)
                    if !session.demoPreview {
                        Button { library.toggleFavorite(project.id, gateway: gateway) } label: {
                            Image(systemName: favorite ? "star.fill" : "star")
                                .foregroundStyle(favorite ? ZLTheme.warning : ZLTheme.muted)
                                .frame(width: 44, height: 44)
                        }.accessibilityLabel((favorite ? "Remove favorite " : "Favorite ") + project.label)
                    }
                }.buttonStyle(.borderless)
            }
        }
        .zlGroupedList()
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search projects")
        .navigationTitle("Choose project").navigationBarTitleDisplayMode(.inline)
    }
}

private struct NewSessionView: View {
    let onCreated: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: SessionManager
    @State private var title = ""
    @State private var agentID = "Zed Agent"
    @State private var switching = false
    @State private var destination: String?
    @State private var choosingProject = false
    @State private var detent = PresentationDetent.medium

    private var project: ZedTarget? {
        session.targets.first { $0.id == (session.demoPreview ? destination : session.targetID) }
    }
    private var titleTooLong: Bool {
        title.trimmingCharacters(in: .whitespacesAndNewlines).utf8.count > 128
    }

    private var ready: Bool {
        !titleTooLong && !switching && destination == session.targetID && session.state == .live &&
            !session.demoPreview && !session.readOnly && !session.creatingThread &&
            session.capabilities.contains("thread.create") && session.createAgents.contains { $0.id == agentID }
    }

    private func choose(_ id: String) async {
        guard !switching else { return }
        switching = true
        defer { switching = false }
        destination = id
        if id != session.targetID && !session.demoPreview { await session.selectTarget(id) }
        guard session.demoPreview || (session.targetID == id && session.state == .live) else {
            destination = session.targetID
            return
        }
        await session.loadCreateOptions()
        if !session.createAgents.contains(where: { $0.id == agentID }) {
            agentID = session.createAgents.first?.id ?? "Zed Agent"
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        dismissZedLinkKeyboard()
                        detent = .large
                        choosingProject = true
                    } label: {
                        HStack(spacing: 12) {
                            ZLGlyph(symbol: "folder")
                            VStack(alignment: .leading, spacing: 3) {
                                Text(project?.displayName(in: session.targets) ?? "Choose project")
                                    .font(.headline).foregroundStyle(ZLTheme.ink)
                                Text(session.profile?.name ?? "Workspace").font(.caption).foregroundStyle(ZLTheme.muted)
                            }
                            Spacer()
                            if session.targets.count > 1 {
                                Text("Switch").font(.subheadline.weight(.medium))
                                Image(systemName: "chevron.right").font(.caption)
                            }
                        }.frame(minHeight: 48).contentShape(Rectangle())
                    }
                    .accessibilityLabel(project?.displayName(in: session.targets) ?? "Choose project")
                    .accessibilityHint(session.targets.count > 1 ? "Switch project for the new session" : "Only one project available")
                    .accessibilityIdentifier("new-session-workspace")
                    .disabled(switching || session.creatingThread || session.targets.count < 2)
                    TextField("Optional title", text: $title)
                        .disabled(session.creatingThread).accessibilityIdentifier("new-session-title")
                } footer: {
                    if titleTooLong {
                        Text("Shorten the title to 128 UTF-8 bytes or less.").foregroundStyle(ZLTheme.warning)
                    } else {
                        Text(session.demoPreview ? "Demo preview · Creation disabled" : "Starts a conversation in the selected Zed workspace.")
                    }
                }
                Section("Agent") {
                    if switching {
                        ProgressView("Loading agents…")
                    } else if session.createAgents.isEmpty, let id = session.targetID {
                        Button("Retry loading agents") { Task { await choose(id) } }
                    } else {
                        ForEach(session.createAgents) { agent in
                            Button { agentID = agent.id } label: {
                                HStack(spacing: 12) {
                                    ZLGlyph(symbol: agent.kind == "external_acp" ? "link" : "sparkles")
                                    Text(agent.name).foregroundStyle(ZLTheme.ink)
                                    Spacer()
                                    if agentID == agent.id { Image(systemName: "checkmark").font(.body.bold()) }
                                }.contentShape(Rectangle()).frame(minHeight: 44)
                            }
                            .accessibilityAddTraits(agentID == agent.id ? .isSelected : [])
                            .disabled(session.creatingThread)
                        }
                    }
                    if !session.issue.isEmpty {
                        Text(session.issue).font(.footnote).foregroundStyle(ZLTheme.warning)
                    }
                }
            }.zlGroupedList().scrollDismissesKeyboard(.interactively)
            .navigationTitle("New Session").navigationBarTitleDisplayMode(.inline)
            .navigationDestination(isPresented: $choosingProject) {
                SessionProjectPicker(selected: destination) { id in
                    choosingProject = false
                    Task { await choose(id) }
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(session.creatingThread || switching) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(session.creatingThread ? "Creating…" : "Create") {
                        Task {
                            if await session.createThread(title: title, agentID: agentID), let id = session.selectedThreadID {
                                dismiss()
                                onCreated(id)
                            }
                        }
                    }.disabled(!ready)
                }
            }
            .task {
                if destination == nil, let id = session.targetID { await choose(id) }
            }
        }
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(session.creatingThread || switching)
    }
}

private struct SessionRow: View {
    let thread: NativeThread
    let workspace: String
    let live: Bool
    let updated: Bool
    let compact: Bool
    let draftFiles: Bool
    let openedAt: Date?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var activity: SessionActivity { SessionActivity(thread) }
    private var tint: Color { activity.attention ? ZLTheme.warning : activity.running ? ZLTheme.focus : ZLTheme.muted }
    private var activityLabel: String {
        let label = activity.running && thread.activity.isWorking ? thread.activity.label : activity.rawValue
        let count = activity == .approval ? thread.approvalCount : activity == .input ? thread.inputCount : nil
        let status = count.map { $0 > 0 ? "\(label) (\($0))" : label } ?? label
        if live && thread.desktopSelected && activity == .ready { return "Selected in Zed" }
        if thread.status == "Saved copy" { return "Saved conversation" }
        return live ? status : "Last known: \(status)"
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZLGlyph(symbol: !live ? "clock" : activity.attention ? "hand.raised" :
                        activity.running ? "waveform" : thread.desktopSelected ? "desktopcomputer" : "bubble.left",
                    tint: live ? tint : ZLTheme.muted, size: compact ? 28 : 34)
                .symbolEffect(.pulse, isActive: live && activity.running && !reduceMotion)
            VStack(alignment: .leading, spacing: 3) {
                Text(thread.title).font(.body.weight(.semibold)).foregroundStyle(ZLTheme.ink).lineLimit(compact ? 1 : 2)
                Text(workspace + " · " + thread.agentName)
                    .font(.caption).foregroundStyle(ZLTheme.muted)
                if !compact || draftFiles || openedAt != nil || thread.desktopSelected || activity.running || activity.attention || updated || !live { statusLine }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.leading, 16).padding(.vertical, compact ? 7 : 14).frame(minHeight: 44).contentShape(Rectangle())
            .overlay(alignment: .leading) {
                if live && (activity.running || activity.attention || thread.desktopSelected) {
                    Capsule().fill(activity.attention ? ZLTheme.warning : ZLTheme.focus)
                        .frame(width: 3).padding(.vertical, 10)
                }
            }
    }

    private var statusLine: some View {
        let status = Text(activityLabel).foregroundColor(tint)
        let detail: Text
        if draftFiles {
            detail = Text("Draft with attachments").foregroundColor(ZLTheme.focus)
        } else if let openedAt {
            detail = Text("Opened \(openedAt, style: .relative) ago").foregroundColor(ZLTheme.muted)
        } else if updated {
            detail = Text("New activity").foregroundColor(ZLTheme.focus)
        } else if live && activity.running, let ms = thread.runningObservedMS {
            detail = Text("Observed for \(ms / 1000)s")
                .foregroundColor(ZLTheme.muted)
        } else if let date = thread.lastActivity {
            detail = Text(date, style: .relative).foregroundColor(ZLTheme.muted)
        } else {
            return status.font(.caption)
        }
        return Text("\(status) · \(detail)").font(.caption)
    }
}

@MainActor struct ConversationView: View {
    @Environment(\.verticalSizeClass) private var heightClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: SessionManager
    @EnvironmentObject private var library: SessionLibrary
    @ObservedObject private var composerLibrary = ComposerLibrary.shared
    let threadID: String
    let wide: Bool
    @Binding var sideTool: WorkspaceSideTool?
    let showSession: (String) -> Void
    let changeSession: (Int) -> Void
    @State private var showingQueue = false
    @State private var showingCommands = false
    @State private var focusComposerAfterCommand = false
    @State private var pendingCommandReplacement: NativeCommand?
    @State private var showingCommandReplacement = false
    @State private var showingRemoteClipboard = false
    @State private var promptScope: ComposerScope?
    @State private var focusComposerAfterInputSheet = false
    @State private var showingDelegateReplacement = false
    @State private var showingRename = false
    @State private var showingUnexposeConfirmation = false
    @State private var showingContext = false
    @State private var showingTerminal = false
    @State private var contextInitialTab: WorkspaceTab = .files
    @State private var reviewExpanded = false
    @State private var selectedChildID: String?
    @State private var showingAgentHistory = false
    @State private var lastKnownTitle = ""
    @State private var showingModelControls = false
    @State private var selectedElicitationID: String?
    @State private var inputResult: String?
    @State private var showingConversationSearch = false
    @State private var showingSessionActions = false
    @State private var pendingAction: SessionAction?
    @State private var actionIdentity: [String] = []
    @State private var showingImages = false
    @ObservedObject private var lockScreen = LockScreenProgress.shared
    @State private var showingAgentErrorDetails = false
    @State private var lastToolFailure: Int?
    @State private var nextReview = 0
    @State private var searchJumpIndex: Int?
    @State private var unreadEntries = 0
    @State private var newActivityWhileReading = false
    @State private var dismissedSlashDraft = ""
    @State private var followsConversation = true
    @State private var scrollHeight: CGFloat = 0
    @State private var pendingReviewVisible = false
    @State private var userScrolling = false
    @State private var followScrollTask: Task<Void, Never>?
    @State private var proposedTitle = ""
    @State private var rewindPoint: NativeRewindPoint?
    @State private var choosingImageFile = false
    @State private var showingSharedItems = false
    @State private var showingDesktopPreviews = false
    @State private var showingUsage = false
    @State private var composerPhoto: PhotosPickerItem?
    @State private var cachedVisibleCount = 24
    @State private var showingPhotoPicker = false
    @State private var imageToReview: DraftPhoto?
    @State private var mediaPreview: RemoteImage?
    @State private var linkedFile: LinkedProjectFile?
    @State private var linkProblem: String?
    @State private var photoScope: [String] = []
    @State private var loadingPhoto = false
    @State private var composerFocused = false

    private var composerScope: ComposerScope? {
        guard let profile = session.profile, let targetID = session.targetID else { return nil }
        return ComposerScope(gatewayID: profile.gatewayID, targetID: targetID)
    }

    private var availablePinnedCommands: [NativeCommand] {
        guard let composerScope else { return [] }
        return composerLibrary.pinned(in: composerScope).compactMap { name in
            session.commands.first(where: { $0.name == name })
        }
    }

    var body: some View {
        withDialogs(screen)
    }

    private var transcriptLayout: some View {
        VStack(spacing: 0) {
            SessionIssueBanner()
            if session.demoPreview {
                Text("DEMO PREVIEW · Try attaching a photo. Sending is off.")
                    .font(.caption).foregroundStyle(ZLTheme.warning).padding(8)
            }
            if let snapshot = session.snapshot, snapshot.threadID == threadID {
                if session.state != .live {
                    let message = session.lastSnapshotAt.map {
                        "Last known conversation · updated \($0.formatted(date: .abbreviated, time: .shortened))"
                    } ?? "Last known conversation · update time unknown"
                    savedConversationBanner(message)
                }
                conversation(snapshot)
                    .onAppear { session.markConversationVisible() }
                if session.state == .live, let error = snapshot.agentError {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(error.title, systemImage: "exclamationmark.triangle")
                            .font(.footnote.weight(.semibold))
                        if error.message.count > 240 {
                            Text(error.message).font(.footnote).lineLimit(2)
                            DisclosureGroup("Full error details", isExpanded: $showingAgentErrorDetails) {
                                ScrollView {
                                    Text(error.message).font(.footnote).textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }.frame(maxHeight: 120)
                            }.font(.footnote)
                        } else {
                            Text(error.message)
                                .font(.footnote)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                        if error.retrying { Text("Desktop Zed is retrying this request.").font(.footnote) }
                    }.foregroundStyle(ZLTheme.warning).padding(.horizontal, 12).padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(ZLTheme.surface).accessibilityIdentifier("native-agent-error")
                }
                if session.state == .live && (inputResult != nil || session.editReview != nil || !session.queuedMessages.isEmpty) { nativeControls }
            } else if let cached = session.cachedConversation(threadID) {
                let detail = session.state != .live ? "Reconnect for current state and earlier messages."
                    : session.threads.contains(where: { $0.id == threadID }) ? "Loading current state from desktop Zed."
                    : "This thread is not currently exposed."
                savedConversationBanner("Saved copy from \(cached.updatedAt.formatted(date: .abbreviated, time: .shortened)). \(detail)")
                if cached.entries.count > cachedVisibleCount {
                    Button("Show earlier saved messages · \(cached.entries.count - cachedVisibleCount) remaining") {
                        followsConversation = false
                        cachedVisibleCount += 24
                    }
                    .font(.footnote).padding(.horizontal, 16).padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                conversation(cached.displaySnapshot(visibleCount: cachedVisibleCount))
                    .onAppear { session.markConversationVisible() }
            } else {
                VStack(spacing: 12) {
                    ContentUnavailableView(session.state == .live && !session.threads.contains(where: { $0.id == threadID }) ? "Session is not exposed" : "Loading native thread", systemImage: "bubble.left", description: Text("Keep this conversation exposed with /remote-control in desktop Zed. Its contents will reload when it becomes available."))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if session.state != .live { recoveryAction.padding(.bottom, 16) }
                    else if session.threads.contains(where: { $0.id == threadID }) {
                        Button("Reload conversation") { Task { await session.select(threadID) } }
                            .buttonStyle(.bordered).padding(.bottom, 16)
                    } else { Button("Back to sessions") { dismiss() }.buttonStyle(.bordered).padding(.bottom, 16) }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var conversationIdentity: [String] {
        let exposed = session.threads.contains { $0.id == threadID }
        return [threadID, session.profile?.id.uuidString ?? "", session.targetID ?? "",
                session.instanceID ?? "", session.epoch ?? "", String(session.state == .live), String(exposed)]
    }

    private var conversationLifecycle: some View {
        transcriptLayout
        .background(ZLTheme.background)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if session.selectedThreadID == threadID { composer }
        }
        .safeAreaInset(edge: .top, spacing: 0) { conversationHeader }
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .task(id: conversationIdentity) {
            guard session.state == .live, session.threads.contains(where: { $0.id == threadID }) else { return }
            if let profile = session.profile, let targetID = session.targetID {
                let recentKey = SessionLibrary.key(profile: profile.gatewayID, target: targetID, thread: threadID)
                if library.recent.first != recentKey { library.opened(recentKey) }
            }
            lastKnownTitle = session.threads.first { $0.id == threadID }?.title ?? "Agent thread"
            if session.selectedThreadID != threadID || session.snapshot == nil { await session.select(threadID) }
            if let snapshot = session.snapshot, snapshot.threadID == threadID, !snapshot.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { lastKnownTitle = snapshot.title }
        }
        .onChange(of: session.snapshot?.title) { _, title in
            if session.snapshot?.threadID == threadID, let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { lastKnownTitle = title }
        }
        .onChange(of: session.cachedConversations.count, initial: true) { _, _ in
            if let title = session.cachedConversation(threadID)?.title, lastKnownTitle.isEmpty { lastKnownTitle = title }
        }
    }

    private var conversationNavigation: some View {
        conversationLifecycle
        .sheet(isPresented: $showingImages) { ConversationImages() }
        .alert("Lock Screen progress", isPresented: Binding(
            get: { lockScreen.problem != nil }, set: { if !$0 { lockScreen.problem = nil } }
        )) { Button("OK", role: .cancel) {} } message: { Text(lockScreen.problem ?? "") }
        .alert("Desktop link unavailable", isPresented: Binding(
            get: { linkProblem != nil }, set: { if !$0 { linkProblem = nil } }
        )) { Button("OK", role: .cancel) {} } message: { Text(linkProblem ?? "") }
        .sheet(item: $linkedFile) { file in
            ProjectLinkPreview(file: file)
        }
        .fullScreenCover(item: $mediaPreview) { ImageViewer(source: $0) }
        .sheet(isPresented: $showingAgentHistory) { SubagentHistoryView() }
        .sheet(isPresented: $showingConversationSearch) {
            ConversationSearchSheet(threadID: threadID) { index in
                followsConversation = false
                searchJumpIndex = index
                showingConversationSearch = false
            }
        }
        .onDisappear { composerFocused = false; followScrollTask?.cancel(); followScrollTask = nil }
        .sheet(isPresented: Binding(get: { selectedChildID != nil }, set: { if !$0 { selectedChildID = nil } })) {
            if let id = selectedChildID { SubagentReader(childID: id) }
        }
    }

    private func runSelectedAction() {
        defer { pendingAction = nil }
        guard actionIdentity == conversationIdentity, let pendingAction else { return }
        switch pendingAction {
        case .search: showingConversationSearch = true
        case .commands: showingCommands = true
        case .prompts: promptScope = composerScope
        case .agent: showingModelControls = true
        case .files: contextInitialTab = .files; showingContext = true
        case .terminal: composerFocused = false; showingTerminal = true
        case .changes: contextInitialTab = .changes; showingContext = true
        case .activity: contextInitialTab = .activity; showingContext = true
        case .reminder: break
        }
    }

    private var composerSheets: some View {
        conversationNavigation
        .sheet(isPresented: $showingSessionActions, onDismiss: runSelectedAction) {
            SessionActions(threadID: threadID) { pendingAction = $0 }
        }
        .sheet(isPresented: $showingCommands, onDismiss: {
            if pendingCommandReplacement != nil { showingCommandReplacement = true }
            else if focusComposerAfterCommand { composerFocused = true; focusComposerAfterCommand = false }
        }) {
            SlashCommandPicker(library: composerLibrary, scope: composerScope) { command in
                chooseSlashCommand(command, fromSheet: true)
            }
        }
        .sheet(isPresented: $showingRemoteClipboard, onDismiss: {
            if focusComposerAfterInputSheet { composerFocused = true; focusComposerAfterInputSheet = false }
        }) {
            RemoteClipboardView(destination: "prompt") { text in
                if appendToDraft(text) { focusComposerAfterInputSheet = true }
            }
        }
        .sheet(item: $promptScope, onDismiss: {
            if focusComposerAfterInputSheet { composerFocused = true; focusComposerAfterInputSheet = false }
        }) { scope in
            PromptSnippetsView(library: composerLibrary, scope: scope, currentDraft: session.draft) { text in
                guard scope == composerScope else {
                    session.reportIssue("The Zed workspace changed. Open Saved prompts again.")
                    return false
                }
                let inserted = appendToDraft(text)
                if inserted { focusComposerAfterInputSheet = true }
                return inserted
            }
        }
        .onChange(of: composerScope) { _, scope in
            if promptScope != scope { promptScope = nil }
            showingCommands = false
            pendingCommandReplacement = nil
            showingCommandReplacement = false
            focusComposerAfterCommand = false
            focusComposerAfterInputSheet = false
        }
        .photosPicker(isPresented: $showingPhotoPicker, selection: $composerPhoto, matching: .images)
        .fileImporter(isPresented: $choosingImageFile, allowedContentTypes: [.image]) { result in
            switch result {
            case .success(let url):
                let scope = photoScope
                guard scope == session.operationScope else { return }
                reviewImported(scope: scope) { try DraftPhoto.readFile(url) }
            case .failure:
                if photoScope == session.operationScope { session.attachmentError = "Couldn’t open the selected file." }
            }
        }
        .sheet(isPresented: $showingSharedItems) { SharedItemsView(canImport: true) }
        .sheet(isPresented: $showingDesktopPreviews) {
            NavigationStack {
                List { DesktopPreviews().id(session.operationScope) }
                    .navigationTitle("Previews").navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("Done") { showingDesktopPreviews = false } }
            }
        }
        .sheet(isPresented: $showingUsage) {
            NavigationStack { UsagePanel().toolbar { Button("Done") { showingUsage = false } } }
        }
        .sheet(item: $imageToReview) { photo in
            ImageAnnotationView(image: photo.image, cancel: { imageToReview = nil }) { data in
                let error = session.attachImage(data, replacing: photo.replacing, scope: photo.scope)
                if error == nil { imageToReview = nil }
                return error
            }
        }
    }

    private var screen: some View {
        composerSheets
        .sheet(isPresented: $showingModelControls) { SessionModelControls() }
        .onChange(of: session.operationScope) { _, _ in selectedElicitationID = nil; inputResult = nil }
        .onChange(of: session.inputResolutions) { _, resolutions in
            guard let id = selectedElicitationID, let message = resolutions[id] else { return }
            selectedElicitationID = nil
            inputResult = message
            UIAccessibility.post(notification: .announcement, argument: message)
        }
        .sheet(isPresented: Binding(get: { selectedElicitationID != nil }, set: { if !$0 { selectedElicitationID = nil } })) {
            NavigationStack {
                ScrollView {
                    if let elicitation = session.elicitations.first(where: { $0.id == selectedElicitationID }) {
                        NativeElicitationView(elicitation: elicitation)
                            .id((session.operationScope + [elicitation.id]).joined(separator: "\n"))
                            .padding(16)
                    } else {
                        let status = selectedElicitationID.flatMap { session.inputResolutions[$0] }
                        ContentUnavailableView(status ?? "Request no longer available", systemImage: "info.circle")
                    }
                }
                .background(ZLTheme.background)
                .navigationTitle("Input requested")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Close") { selectedElicitationID = nil } } }
            }
        }
        .confirmationDialog("Run desktop action?", isPresented: Binding(get: { session.localCommandConfirmation != nil }, set: { if !$0 { session.localCommandConfirmation = nil } })) {
            Button("Run /" + (session.localCommandConfirmation?.name ?? "")) { Task { await session.confirmLocalCommand() } }
        } message: { Text(session.localCommandConfirmation?.confirmation ?? "Confirm this desktop action.") }
        .onChange(of: session.localExposureStopped) { _, stopped in if stopped { dismiss() } }
        .onChange(of: showingTerminal) { _, open in if open { sideTool = nil } }
        .onChange(of: showingContext) { _, open in if open { sideTool = nil } }
        .fullScreenCover(isPresented: $showingTerminal) { NativeTerminalScreen() }
        .sheet(isPresented: $showingContext, onDismiss: {
            if let selected = session.selectedThreadID, selected != threadID,
               session.snapshot?.threadID == selected { showSession(selected) }
        }) { NativeContextSheet(initialTab: contextInitialTab) }
        .task(id: showingPhotoPicker ? nil : composerPhoto) {
            guard !showingPhotoPicker, let item = composerPhoto else { return }
            let scope = photoScope
            loadingPhoto = true
            defer {
                if composerPhoto == item { composerPhoto = nil; loadingPhoto = false }
            }
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                let image = await Task.detached(priority: .userInitiated) { DraftPhoto.decode(data) }.value
                try Task.checkCancellation()
                guard scope == session.operationScope, session.selectedThreadID == threadID else {
                    session.attachmentError = "Conversation changed. Choose the photo again."
                    return
                }
                guard let image else { throw CocoaError(.fileReadCorruptFile) }
                imageToReview = DraftPhoto(image: image, scope: scope)
            } catch {
                if !Task.isCancelled && scope == session.operationScope {
                    session.attachmentError = "Couldn’t open this photo. Check that it’s downloaded or choose another image."
                }
            }
        }
    }

    private var canPickPhoto: Bool {
        session.state == .live && session.selectedThreadID == threadID && !session.readOnly &&
            !loadingPhoto && !showingPhotoPicker && !choosingImageFile && composerPhoto == nil && imageToReview == nil
    }

    private func reviewImported(scope: [String], read: @escaping @Sendable () throws -> Data) {
        loadingPhoto = true
        Task { @MainActor in
            defer { loadingPhoto = false }
            let image = await Task.detached(priority: .userInitiated) {
                (try? read()).flatMap { DraftPhoto.decode($0) }
            }.value
            guard scope == session.operationScope, session.selectedThreadID == threadID,
                  session.state == .live, !session.readOnly else { return }
            guard let image else {
                session.attachmentError = "Choose a downloaded image up to 32 MB."
                return
            }
            imageToReview = DraftPhoto(image: image, scope: scope)
        }
    }

    private func preparePhoto() -> Bool {
        guard canPickPhoto else { return false }
        composerFocused = false
        guard session.capabilities.contains("thread.attachments") else {
            session.attachmentError = "Enable allow_attachments in ZedLink settings on your desktop."
            return false
        }
        guard session.supportsImages != false else {
            session.attachmentError = "This model can’t read images. Choose a different model in Agent settings."
            return false
        }
        guard session.attachments.count + session.contextPaths.count < 8 else {
            session.attachmentError = "Remove an attachment first. The limit is eight."
            return false
        }
        session.attachmentError = nil
        photoScope = session.operationScope
        return true
    }

    private func choosePhoto(paste: Bool = false) {
        guard preparePhoto() else { return }
        #if DEBUG
        if session.demoPreview, !paste, ProcessInfo.processInfo.arguments.contains("--zedlink-sample-photo") {
            let bounds = CGRect(x: 0, y: 0, width: 320, height: 180)
            let sample = UIGraphicsImageRenderer(bounds: bounds).image { context in
                UIColor.systemIndigo.setFill()
                context.fill(bounds)
                UIColor.systemTeal.setFill()
                context.cgContext.fillEllipse(in: bounds.insetBy(dx: 100, dy: 30))
            }
            imageToReview = DraftPhoto(image: sample, scope: photoScope)
            return
        }
        #endif
        if paste {
            let scope = photoScope
            let board = UIPasteboard.general
            let revision = board.changeCount
            loadingPhoto = true
            Task { @MainActor in
                defer { loadingPhoto = false }
                guard scope == session.operationScope else { return }
                guard board.changeCount == revision else {
                    session.attachmentError = "The clipboard changed. Paste the screenshot again."
                    return
                }
                let image = await MessageTextView.pastedImage(from: board)
                guard scope == session.operationScope, session.selectedThreadID == threadID,
                      session.state == .live, !session.readOnly else { return }
                guard let image else {
                    session.attachmentError = "Copy the screenshot as an image and paste again, or choose it from Photos."
                    return
                }
                imageToReview = DraftPhoto(image: image, scope: scope)
            }
        } else {
            showingPhotoPicker = true
        }
    }

    private func withDialogs(_ screen: some View) -> some View {
        screen
        .sheet(isPresented: $showingQueue) {
            NativeQueueView(scope: session.operationScope)
                .presentationDetents([.medium, .large])
        }
        .confirmationDialog("Replace your draft?", isPresented: $showingDelegateReplacement) {
            Button("Replace with delegated task draft", role: .destructive) {
                session.prepareSubagentTask(); composerFocused = true
            }
        } message: {
            Text("Your current message has not been sent. Replacing it will discard that draft.")
        }
        .confirmationDialog("Replace your draft with a slash command?", isPresented: $showingCommandReplacement) {
            if let command = pendingCommandReplacement {
                Button("Use /\(command.name)", role: .destructive) {
                    session.insertCommand(command)
                    dismissedSlashDraft = session.draft
                    if let composerScope { composerLibrary.recordChoice(command.name, in: composerScope) }
                    pendingCommandReplacement = nil
                    composerFocused = true
                }
            }
        } message: {
            Text("Your current message has not been sent. Choosing a slash command will replace that draft.")
        }
        .onChange(of: showingCommandReplacement) { _, isPresented in
            if !isPresented { pendingCommandReplacement = nil }
        }
        .alert("Rename session", isPresented: $showingRename) {
            TextField("Session title", text: $proposedTitle)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { Task { _ = await session.renameSelectedThread(to: proposedTitle) } }
                .disabled(proposedTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: { Text("The title also changes in desktop Zed.") }
        .confirmationDialog("Stop exposing this session?", isPresented: $showingUnexposeConfirmation) {
            Button("Stop exposing", role: .destructive) {
                Task { if await session.unexposeSelectedThread() { dismiss() } }
            }
        } message: { Text("The Agent keeps running in desktop Zed. Remote access to this session stops.") }
        .confirmationDialog("Rewind this conversation?", isPresented: rewindDialogShown) {
            Button("Rewind", role: .destructive) {
                if let point = rewindPoint { Task { await session.rewind(to: point) } }
                rewindPoint = nil
            }
        } message: { Text("Messages and Agent edits after this point may be removed.") }
    }

    private var rewindDialogShown: Binding<Bool> {
        Binding(get: { rewindPoint != nil }, set: { if !$0 { rewindPoint = nil } })
    }

    private func savedConversationBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Label(message, systemImage: "clock.arrow.circlepath")
                .font(.caption).foregroundStyle(ZLTheme.warning)
                .frame(maxWidth: .infinity, alignment: .leading)
            if session.state != .live && session.issue.isEmpty {
                Button {
                    if session.profile == nil { session.showConnections = true }
                    else { Task { await session.refresh() } }
                } label: {
                    Image(systemName: session.profile == nil ? "network" : "arrow.clockwise")
                        .frame(width: 44, height: 44)
                }
                .disabled(session.profile != nil && (session.state == .connecting || session.state == .reconnecting))
                .accessibilityLabel(session.profile == nil ? "Choose connection" : "Reconnect to desktop Zed")
                .accessibilityIdentifier("conversation-reconnect")
            }
        }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.vertical, 6)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("saved-conversation-banner")
    }

    private var recoveryAction: some View {
        Group {
            if session.profile == nil {
                Button("Choose connection") { session.showConnections = true }
            } else {
                Button("Reconnect to desktop Zed") { Task { await session.refresh() } }
                    .disabled(session.state == .connecting || session.state == .reconnecting)
            }
        }.buttonStyle(.bordered).frame(minHeight: 44)
            .accessibilityIdentifier("conversation-reconnect")
    }

    private var terminalShortcut: some View {
        Button {
            composerFocused = false
            if wide { sideTool = sideTool == .terminal ? nil : .terminal }
            else { showingTerminal = true }
        } label: { Image(systemName: "terminal").frame(width: 44, height: 44) }
        .accessibilityLabel("Toggle terminal").accessibilityIdentifier("chat-terminal")
        .keyboardShortcut("\u{60}", modifiers: .command)
    }

    private var conversationHeader: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    backButton
                    headerTitle.frame(minWidth: 108, maxWidth: .infinity, alignment: .leading)
                    if session.capabilities.contains("terminal.list") { terminalShortcut }
                    if !composerFocused {
                        changesButton
                        workspaceButton
                    }
                    headerActions
                }
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) {
                        backButton
                        Spacer(minLength: 0)
                        if session.capabilities.contains("terminal.list") { terminalShortcut }
                        changesButton
                        workspaceButton
                        headerActions
                    }
                    headerTitle.padding(.horizontal, 12).padding(.bottom, 8)
                }
            }.padding(.horizontal, 8).padding(.vertical, 4).buttonStyle(.plain)
            Hairline()
        }.background(ZLTheme.background).foregroundStyle(ZLTheme.ink)
    }

    private var backButton: some View {
        Button { composerFocused = false; dismiss() } label: {
            Image(systemName: "chevron.left").font(.headline).frame(width: 44, height: 44)
        }.accessibilityLabel("Back to sessions").accessibilityIdentifier("back-to-sessions")
    }

    private var headerTitle: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(lastKnownTitle.isEmpty ? "Agent thread" : lastKnownTitle)
                .font(.headline).lineLimit(composerFocused ? 1 : 2)
            if !composerFocused, let workspace = session.targets.first(where: { $0.id == session.targetID }) {
                Text(workspace.displayName(in: session.targets)).font(.caption).foregroundStyle(ZLTheme.muted).lineLimit(1)
            }
            if session.state != .live { ConnectionStatusView(state: session.state) }
            if session.state == .live && !session.controlsIssue.isEmpty {
                Button { Task { await session.refreshSessionControls() } } label: {
                    Label("Controls need refresh", systemImage: "exclamationmark.circle")
                        .font(.caption2).foregroundStyle(ZLTheme.warning)
                }
                .accessibilityHint("Retries loading session controls; the conversation is live")
            }
            if session.state == .live, let snapshot = session.snapshot, snapshot.threadID == threadID,
               snapshot.isBusy || waitingForUser(snapshot) {
                agentProgress(snapshot)
            }

        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 40).onEnded { value in
            if abs(value.translation.width) > 2 * abs(value.translation.height) {
                changeSession(value.translation.width < 0 ? 1 : -1)
            }
        })
        .accessibilityAction(named: "Next session") { changeSession(1) }
        .accessibilityAction(named: "Previous session") { changeSession(-1) }
        .accessibilityIdentifier("conversation-title")
    }

    private var workspaceButton: some View {
        Button { composerFocused = false; contextInitialTab = .files; showingContext = true } label: {
            Image(systemName: "folder").frame(width: 44, height: 44)
        }.accessibilityLabel("Workspace").accessibilityIdentifier("open-workspace")
    }

    private var changesButton: some View {
        Button { composerFocused = false; contextInitialTab = .changes; showingContext = true } label: {
            Image(systemName: "doc.text.magnifyingglass").frame(width: 44, height: 44)
        }.accessibilityLabel("Project changes").accessibilityIdentifier("open-changes")
    }

    private var headerActions: some View {
        Menu {
            if session.state == .live && !session.demoPreview {
                if !session.readOnly && session.capabilities.contains("page.list") {
                    Button("Desktop previews", systemImage: "display") {
                        composerFocused = false; showingDesktopPreviews = true
                    }
                }
                Button("Model usage & hardware", systemImage: "chart.bar") {
                    composerFocused = false; showingUsage = true
                }
            }
            if wide && session.capabilities.contains("project.files") {
                Button("Files beside chat", systemImage: "rectangle.split.2x1") { sideTool = .files }
            }
            if session.capabilities.contains("terminal.list") {
                Button("Open terminal", systemImage: "terminal") {
                    composerFocused = false
                    showingTerminal = true
                }
            }
            Text(session.demoPreview ? "Demo preview · No connection" : "Connection: \(session.state.label)")
            if session.state == .live && !session.controlsIssue.isEmpty {
                Text("Session controls: \(session.controlsIssue)")
                Button("Retry session controls", systemImage: "arrow.clockwise") {
                    Task { await session.refreshSessionControls() }
                }
            }
            if session.state == .live && (session.capabilities.contains("thread.image") || session.capabilities.contains("project.image")) {
                Button("Conversation images", systemImage: "photo.on.rectangle") { showingImages = true }
            }
            if let followed = lockScreen.matching(session) {
                Button("Stop following agent \(followed.slot)", systemImage: "stop.circle") {
                    Task { await lockScreen.stop(id: followed.id) }
                }
                Text(followed.status)
            } else if session.state == .live && !session.demoPreview && session.snapshot?.currentTurnID != nil &&
                        Bundle.main.object(forInfoDictionaryKey: "NSSupportsLiveActivities") as? Bool == true {
                Button("Follow on Lock Screen", systemImage: "lock.rectangle.stack") {
                    Task { await session.followOnLockScreen() }
                }.disabled(lockScreen.starting)
            }
            if !lockScreen.follows.isEmpty {
                Button("Stop all Lock Screen activities (\(lockScreen.follows.count))", systemImage: "stop.circle") {
                    Task { await lockScreen.stop() }
                }
            }
            Button("Session actions", systemImage: "command") {
                composerFocused = false
                actionIdentity = conversationIdentity
                showingSessionActions = true
            }.keyboardShortcut("k", modifiers: .command)
            Button("Find in conversation", systemImage: "magnifyingglass") { showingConversationSearch = true }
            if !session.delivery.isEmpty { Menu("Recent delivery status") { Text(session.delivery) } }
            Button("Reconnect and refresh", systemImage: "arrow.clockwise") {
                Task { await session.refresh() }
            }.disabled(session.profile == nil)
            Button("Agent history", systemImage: "person.2") { composerFocused = false; showingAgentHistory = true }
            Button("Agent settings", systemImage: "slider.horizontal.3") { composerFocused = false; showingModelControls = true }
            Button("Draft delegated task", systemImage: "arrow.triangle.branch") {
                if session.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    session.prepareSubagentTask(); composerFocused = true
                }
                else { showingDelegateReplacement = true }
            }.disabled(session.state != .live)
                .accessibilityIdentifier("delegate-subagent-task")
            Button("Rename session", systemImage: "pencil") {
                proposedTitle = session.snapshot?.title ?? ""; showingRename = true
            }.disabled(!session.capabilities.contains("thread.rename"))
            Button("Stop exposing", systemImage: "eye.slash", role: .destructive) { showingUnexposeConfirmation = true }
                .disabled(!session.capabilities.contains("thread.unexpose"))
        } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44) }
            .accessibilityLabel("Session actions")
    }

    private func conversation(_ snapshot: ThreadSnapshot) -> some View {
        let live = session.state == .live && session.snapshot?.threadID == snapshot.threadID
        let linkedCalls = Set(snapshot.entryMeta.compactMap { $0?.callID })
        let linkedQuestions = Set(snapshot.entryMeta.compactMap { $0?.elicitationID })
        let fallbackApprovals = live ? snapshot.pendingApprovals.filter { $0.subagentID != nil || !linkedCalls.contains($0.id) } : []
        let fallbackQuestions = live ? session.elicitations.filter { !linkedQuestions.contains($0.id) } : []
        var matchingReviewIndex: Int? = nil
        if let approval = snapshot.pendingApprovals.first, approval.subagentID == nil {
            matchingReviewIndex = snapshot.entryMeta.firstIndex { $0?.callID == approval.id }
        } else if snapshot.pendingApprovals.isEmpty, let question = session.elicitations.first {
            matchingReviewIndex = snapshot.entryMeta.firstIndex { $0?.elicitationID == question.id }
        }
        let reviewIndex = live ? matchingReviewIndex.map { snapshot.entryStartIndex + $0 } : nil
        let failures = snapshot.entryMeta.indices.filter { snapshot.entryMeta[$0]?.toolFailed == true }
            .map { snapshot.entryStartIndex + $0 }.reversed()
        let reviews = snapshot.pendingApprovals.compactMap { approval -> Int? in
            guard approval.subagentID == nil,
                  let offset = snapshot.entryMeta.firstIndex(where: { $0?.callID == approval.id }) else { return nil }
            return snapshot.entryStartIndex + offset
        }
        let questions = session.elicitations.compactMap { question -> Int? in
            guard let offset = snapshot.entryMeta.firstIndex(where: { $0?.elicitationID == question.id }) else { return nil }
            return snapshot.entryStartIndex + offset
        }
        let destinations = reviews + questions
        let reviewCount = destinations.count + (fallbackApprovals.isEmpty ? 0 : 1) + (fallbackQuestions.isEmpty ? 0 : 1)
        let showReviewShortcut = live && (!pendingReviewVisible || reviewCount > 1) && reviewCount > 0
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if snapshot.entries.isEmpty {
                        ContentUnavailableView(snapshot.totalEntries == 0 ? "No messages yet" : "Conversation is loading", systemImage: "bubble.left", description: Text(snapshot.totalEntries == 0 ? "Send a message to begin this native Zed session." : "The latest messages will appear here when desktop Zed returns them."))
                            .frame(maxWidth: .infinity, minHeight: 260)
                            .accessibilityIdentifier("conversation-empty-state")
                    }
                    let activeChildren = snapshot.subagents.filter { child in child.isActive || snapshot.pendingApprovals.contains { $0.subagentID == child.id } }
                    if !activeChildren.isEmpty {
                        Text("PARALLEL AGENTS · \(snapshot.subagents.filter(\.isActive).count) ACTIVE")
                            .font(.caption.monospaced()).foregroundStyle(ZLTheme.muted).padding(.horizontal, 16).padding(.top, 8)
                        ForEach(activeChildren) { child in
                            let needsApproval = snapshot.pendingApprovals.contains { $0.subagentID == child.id }
                            Button { composerFocused = false; selectedChildID = child.id } label: {
                                HStack(spacing: 10) {
                                    if needsApproval { Image(systemName: "hand.raised").foregroundStyle(ZLTheme.warning) }
                                    else if child.isActive { ProgressView().controlSize(.small) }
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(child.title).font(.subheadline).lineLimit(2)
                                        Text("\(needsApproval ? "Approval needed" : child.status) · \(child.totalEntries > 0 ? child.totalEntries : child.entries.count) entries").font(.caption).foregroundStyle(ZLTheme.muted)
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                    Image(systemName: "chevron.right")
                                }.padding(.horizontal, 16).padding(.vertical, 10)
                            }.buttonStyle(.plain)
                            Hairline()
                        }
                    }
                    if snapshot.hasOlderEntries && session.state == .live && session.snapshot?.threadID == snapshot.threadID {
                        Button("Load earlier conversation · \(snapshot.entryStartIndex) remaining") {
                            followsConversation = false
                            Task { await session.loadEarlierHistory() }
                        }
                        .font(.footnote).foregroundStyle(ZLTheme.muted)
                        .padding(.horizontal, 16).padding(.vertical, 12)
                    }
                    ForEach(snapshot.entryStartIndex..<(snapshot.entryStartIndex + snapshot.entries.count), id: \.self) { entryIndex in
                        transcriptRow(snapshot, index: entryIndex, live: live, reviewIndex: reviewIndex)
                            .id(entryIndex)
                        Hairline().padding(.horizontal, 14)
                    }
                    if !fallbackApprovals.isEmpty {
                        approvalStack(fallbackApprovals).id("pending-review")
                            .background { if reviewIndex == nil { reviewPosition } }
                    }
                    if !fallbackQuestions.isEmpty {
                        elicitationStack(fallbackQuestions).id("pending-input")
                            .background { if reviewIndex == nil && fallbackApprovals.isEmpty { reviewPosition } }
                    }
                    Color.clear.frame(height: 1).id("conversation-bottom")
                        .background(GeometryReader { geometry in
                            Color.clear.preference(key: ConversationScrollMetrics.self, value: ["bottom": geometry.frame(in: .named("conversation-scroll")).maxY])
                        })
                }
            }
            .accessibilityIdentifier("chat-transcript")
            .coordinateSpace(name: "conversation-scroll")
            .background(GeometryReader { geometry in Color.clear.preference(key: ConversationScrollMetrics.self, value: ["height": geometry.size.height]) })
            .onPreferenceChange(ConversationScrollMetrics.self) { metrics in
                if let height = metrics["height"] { scrollHeight = height }
                if let top = metrics["reviewTop"], let bottom = metrics["reviewBottom"], scrollHeight > 0 {
                    pendingReviewVisible = min(bottom, scrollHeight) - max(top, 0) >= 44
                } else { pendingReviewVisible = false }
                if userScrolling, let bottom = metrics["bottom"], scrollHeight > 0 {
                    followsConversation = bottom >= 0 && bottom <= scrollHeight + 50
                    if followsConversation { unreadEntries = 0; newActivityWhileReading = false }
                }
            }
            .simultaneousGesture(DragGesture().onChanged { _ in userScrolling = true; followsConversation = false }.onEnded { _ in userScrolling = false })
            .scrollDismissesKeyboard(.interactively)
            .overlay(alignment: .trailing) {
                if !composerFocused && !followsConversation {
                    PromptMap(prompts: PromptMark.marks(snapshot.entries, startingAt: snapshot.entryStartIndex)) { index in
                        followScrollTask?.cancel()
                        followsConversation = false
                        searchJumpIndex = index
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if showReviewShortcut || !failures.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 14) {
                            if showReviewShortcut {
                                Button {
                                    followScrollTask?.cancel()
                                    followsConversation = false
                                    composerFocused = false
                                    let index = nextReview % max(reviewCount, 1)
                                    nextReview = (index + 1) % max(reviewCount, 1)
                                    if index < destinations.count { proxy.scrollTo(destinations[index], anchor: .bottom) }
                                    else if index == destinations.count && !fallbackApprovals.isEmpty {
                                        proxy.scrollTo("pending-review", anchor: .center)
                                    } else if !fallbackQuestions.isEmpty {
                                        proxy.scrollTo("pending-input", anchor: .center)
                                    }
                                } label: {
                                    Label(snapshot.pendingApprovals.isEmpty ? "Review input" : "Approvals \(snapshot.pendingApprovals.count)",
                                          systemImage: "hand.raised")
                                }.foregroundStyle(ZLTheme.warning).accessibilityIdentifier("review-pending-action")
                                    .accessibilityHint("Jump to the next outstanding approval or question")
                            }
                            if !failures.isEmpty {
                                Button {
                                    let indices = Array(failures)
                                    let current = lastToolFailure.flatMap { indices.firstIndex(of: $0) } ?? -1
                                    let destination = indices[(current + 1) % indices.count]
                                    lastToolFailure = destination
                                    followScrollTask?.cancel()
                                    followsConversation = false
                                    composerFocused = false
                                    proxy.scrollTo(destination, anchor: .center)
                                } label: {
                                    Label("Errors \(failures.count)", systemImage: "exclamationmark.triangle")
                                }.foregroundStyle(ZLTheme.danger).accessibilityIdentifier("jump-to-error")
                            }
                        }.font(.subheadline.weight(.medium)).buttonStyle(.borderless)
                            .frame(minHeight: 44).padding(.horizontal, 16)
                    }.background(ZLTheme.surface)
                }
                if !followsConversation {
                    HStack {
                        Spacer()
                        Button {
                            followScrollTask?.cancel()
                            followsConversation = true; unreadEntries = 0; newActivityWhileReading = false
                            dismissZedLinkKeyboard()
                            proxy.scrollTo("conversation-bottom", anchor: .bottom)
                        } label: {
                            Label(unreadEntries > 0 ? "Latest · \(unreadEntries) new" : newActivityWhileReading ? "Latest · new activity" : "Latest", systemImage: "arrow.down")
                                .font(.caption).frame(minHeight: 44)
                        }
                            .buttonStyle(.plain).accessibilityIdentifier("jump-to-latest")
                            .accessibilityHint("Scrolls to the newest Agent message")
                    }.padding(.horizontal, 16).background(ZLTheme.background)
                        .overlay(alignment: .top) { Hairline() }
                }
            }
            .task(id: [snapshot.instanceID, snapshot.epoch, snapshot.threadID]) {
                followsConversation = true
                unreadEntries = 0; newActivityWhileReading = false
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled, followsConversation, !snapshot.entries.isEmpty else { return }
                proxy.scrollTo("conversation-bottom", anchor: .bottom)
            }
            .onChange(of: snapshot.totalEntries) { old, new in
                if !followsConversation { unreadEntries += max(0, new - old) }
            }
            .onChange(of: snapshot.entries.last) { _, _ in
                guard followsConversation else { newActivityWhileReading = true; return }
                followScrollTask?.cancel()
                followScrollTask = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(90))
                    guard !Task.isCancelled, followsConversation else { return }
                    proxy.scrollTo("conversation-bottom", anchor: .bottom)
                }
            }
            .onChange(of: searchJumpIndex) { _, index in
                guard let index else { return }
                proxy.scrollTo(index, anchor: .center)
                searchJumpIndex = nil
            }
        }
    }

    private var reviewPosition: some View {
        GeometryReader { geometry in
            Color.clear.preference(key: ConversationScrollMetrics.self, value: [
                "reviewTop": geometry.frame(in: .named("conversation-scroll")).minY,
                "reviewBottom": geometry.frame(in: .named("conversation-scroll")).maxY,
            ])
        }
    }

    private func openConversationLink(_ url: URL, live: Bool) -> OpenURLAction.Result {
        if !LocalPage.accepts(url), let scheme = url.scheme?.lowercased(),
           ["https", "http", "mailto", "tel"].contains(scheme) { return .systemAction }
        guard live, session.state == .live, session.selectedThreadID == threadID else {
            linkProblem = "Reconnect to this conversation to open a desktop link."
            return .handled
        }
        composerFocused = false
        if LocalPage.accepts(url) {
            previewPage(url)
        } else if let path = RemoteImage.relativeFile(url.relativeString) {
            let image = RemoteImage.supports(path)
            if !session.capabilities.contains(image ? "project.image" : "project.file") {
                linkProblem = "Opening this file needs project context access in desktop Zed."
            } else if image {
                mediaPreview = RemoteImage(scope: session.operationScope, location: .file(path))
            } else {
                linkedFile = LinkedProjectFile(path: path, scope: session.operationScope)
            }
        } else {
            linkProblem = "This link can’t open on iPhone. Ask for a path relative to the shared project or an HTTPS link."
        }
        return .handled
    }

    private func previewPage(_ url: URL) {
        guard session.selectedThreadID == threadID, session.state == .live else { return }
        composerFocused = false
        mediaPreview = RemoteImage(scope: session.operationScope, location: .page(url))
    }

    private func transcriptRow(_ snapshot: ThreadSnapshot, index: Int, live: Bool, reviewIndex: Int?) -> some View {
        let offset = index - snapshot.entryStartIndex
        let meta = snapshot.entryMeta.indices.contains(offset) ? snapshot.entryMeta[offset] : nil
        let question = live ? session.elicitations.first { $0.id == meta?.elicitationID } : nil
        return VStack(alignment: .leading, spacing: 0) {
            if question == nil {
                NativeEntryView(markdown: snapshot.entries[offset], index: index,
                                thinkingLive: live && snapshot.isBusy && !waitingForUser(snapshot) && session.liveActivity.phase != "paused_tool" && index == snapshot.totalEntries - 1)
                    .equatable()
                    .environment(\.openURL, OpenURLAction { url in
                        openConversationLink(url, live: live)
                    })
                if live && !session.readOnly {
                    ForEach(LocalPage.links(in: snapshot.entries[offset]), id: \.self) { url in
                        Button { previewPage(url) } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Preview desktop page").font(.subheadline.weight(.semibold))
                                    Text(url.absoluteString).font(.caption.monospaced()).lineLimit(2).truncationMode(.middle)
                                }
                            } icon: { Image(systemName: "globe") }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .padding(10).background(ZLTheme.focus.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
                        }.padding(.horizontal, 16).padding(.bottom, 10)
                    }
                }
            }
            if live {
                let files = RemoteImage.linkedFiles(in: snapshot.entries[offset], scope: session.operationScope)
                if !files.isEmpty {
                    if session.capabilities.contains("project.image") {
                        ImageGrid(images: files).padding(.horizontal, 16).padding(.bottom, 10)
                    } else {
                        Label("Enable project context in desktop Zed to open linked images.", systemImage: "photo")
                            .font(.footnote).foregroundStyle(ZLTheme.muted)
                            .padding(.horizontal, 16).padding(.bottom, 10)
                    }
                }
            }
            if live, session.capabilities.contains("thread.tool_output"),
               let meta, meta.outputAvailable, let call = meta.callID {
                ToolOutputReader(call: call, scope: session.operationScope)
                    .id(session.operationScope + [call])
                    .padding(.horizontal, 16)
            }
            if live, session.capabilities.contains("thread.image"), let meta, !meta.imageIDs.isEmpty {
                ImageGrid(images: RemoteImage.entries(meta.imageIDs, index: index, scope: session.operationScope))
                    .padding(.horizontal, 16).padding(.bottom, 10)
            }
            if let question {
                elicitationRow(question).background { if index == reviewIndex { reviewPosition } }
            }
            if live, let approval = snapshot.pendingApprovals.first(where: { $0.subagentID == nil && $0.id == meta?.callID }) {
                NativeApprovalView(approval: approval).padding(12)
                    .background { if index == reviewIndex { reviewPosition } }
            }
            if live, !snapshot.isBusy, session.capabilities.contains("thread.rewind"),
               let point = snapshot.rewindPoints.first(where: { $0.entryIndex == index }) {
                Button("Rewind conversation here", role: .destructive) { rewindPoint = point }
                    .font(.caption).padding(.horizontal, 16).padding(.bottom, 8)
            }
        }
    }

    private func approvalStack(_ approvals: [NativeApproval]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if approvals.count == 1 {
                NativeApprovalView(approval: approvals[0])
                    .padding(.horizontal, 12).padding(.vertical, 9)
            } else {
                Text("\(approvals.count) requests need your decision")
                    .font(.footnote.weight(.semibold)).padding(.horizontal, 16).padding(.top, 9)
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(approvals, id: \.viewIdentity) { NativeApprovalView(approval: $0) }
                    }.padding(.horizontal, 12).padding(.vertical, 9)
                }.frame(maxHeight: 320)
            }
        }
        .background(ZLTheme.background)
        .overlay(alignment: .top) { Hairline() }
    }

    private func elicitationStack(_ elicitations: [NativeElicitation]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if elicitations.count > 2 {
                Text("\(elicitations.count) input requests")
                    .font(.footnote.weight(.semibold)).padding(.horizontal, 16).padding(.top, 8)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(elicitations) { elicitation in elicitationRow(elicitation) }
                    }
                }.frame(maxHeight: 180)
            } else {
                ForEach(elicitations) { elicitation in elicitationRow(elicitation) }
            }
        }
        .background(ZLTheme.warning.opacity(0.07))
        .overlay(alignment: .top) { Hairline() }
    }

    private func elicitationRow(_ elicitation: NativeElicitation) -> some View {
        VStack(spacing: 0) {
            Button { composerFocused = false; inputResult = nil; selectedElicitationID = elicitation.id } label: {
                HStack(spacing: 10) {
                    Image(systemName: "hand.raised").foregroundStyle(ZLTheme.warning)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Input requested").font(.footnote.weight(.semibold))
                        Text(elicitation.message).font(.footnote).lineLimit(2)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right")
                }
                .frame(minHeight: 44)
                .padding(.horizontal, 16).padding(.vertical, 7)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("input-request-" + elicitation.id)
            Hairline()
        }
    }

    private var nativeControls: some View {
        VStack(spacing: 8) {
            if let result = inputResult {
                HStack {
                    Label(result, systemImage: "info.circle").font(.footnote.weight(.medium))
                    Spacer()
                    Button { inputResult = nil } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44)
                    }.accessibilityLabel("Dismiss input status")
                }.padding(.leading, 12)
            }
            if let review = session.editReview {
                if session.capabilities.contains("changes.snapshot") {
                    Button {
                        composerFocused = false
                        contextInitialTab = .changes
                        showingContext = true
                    } label: {
                        HStack {
                            Label(review.summary, systemImage: "square.and.pencil")
                            Spacer()
                            Image(systemName: "chevron.right")
                        }.font(.footnote).frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityHint("Opens the working tree diff and Agent edit decisions")
                        .accessibilityIdentifier("review-agent-edits")
                } else {
                    DisclosureGroup(review.summary, isExpanded: $reviewExpanded) {
                        AgentEditDecisions(review: review)
                    }.font(.footnote).frame(minHeight: 44)
                }
            }
            if !session.queuedMessages.isEmpty {
                Button {
                    composerFocused = false
                    showingQueue = true
                } label: {
                    HStack {
                        Label("\(session.queuedMessages.count) queued", systemImage: "list.bullet")
                        Spacer()
                        Text("Manage")
                        Image(systemName: "chevron.right").font(.caption)
                    }.font(.subheadline).frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityIdentifier("review-queue")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 4)
        .background(ZLTheme.surface).overlay(alignment: .top) { Hairline() }
        .disabled(session.state != .live)
    }

    @ViewBuilder private var attachmentTray: some View {
        if let warning = session.draftSaveIssue {
            Label(warning, systemImage: "lock.trianglebadge.exclamationmark").font(.caption).foregroundStyle(ZLTheme.warning)
        }
        if loadingPhoto {
            ProgressView("Preparing photo…").font(.footnote).padding(.horizontal, 10)
        }
        if !session.attachments.isEmpty || !session.contextPaths.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(session.attachments) { image in
                        DraftThumbnail(attachment: image) { preview in
                            composerFocused = false
                            imageToReview = DraftPhoto(image: preview, scope: session.operationScope, replacing: image.id)
                        } remove: {
                            session.attachments.removeAll { $0.id == image.id }
                            session.attachmentError = nil
                        }
                    }
                    ForEach(Array(session.contextPaths).sorted(), id: \.self) { path in
                        Button {
                            session.contextPaths.remove(path)
                            session.attachmentError = nil
                        } label: { Label(path, systemImage: "xmark.circle").frame(minHeight: 44) }
                    }
                }.font(.caption).padding(.horizontal, 6)
            }.accessibilityIdentifier("prompt-attachments")
        }
        if let error = session.attachmentError {
            HStack {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(ZLTheme.warning)
                Spacer(minLength: 0)
                Button { session.attachmentError = nil } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44)
                }.accessibilityLabel("Dismiss attachment error")
            }.font(.footnote).padding(.leading, 8).accessibilityIdentifier("attachment-error")
        } else if session.needsCaption && session.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Text(session.contextPaths.isEmpty
                 ? "This version of Zed needs a caption with the photo."
                 : "Add a message to send project files.")
                .font(.footnote).foregroundStyle(ZLTheme.muted).padding(.horizontal, 10)
        }
    }

    private var readyToSend: Bool {
        guard !loadingPhoto, composerPhoto == nil, session.selectedThreadID == threadID, session.canSend else { return false }
        return !session.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
            (!session.needsCaption && !session.attachments.isEmpty)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            let remaining = PendingSend.maximumPromptBytes - session.draftBytes
            if remaining < 300 {
                Text(remaining < 0 ? "Shorten your message by \(-remaining) UTF-8 bytes." : "\(remaining) UTF-8 bytes remaining")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(remaining < 0 ? ZLTheme.warning : ZLTheme.muted)
                    .padding(.horizontal, 12)
                    .accessibilityIdentifier("message-length")
            }
            if !composerFocused, session.state == .live, session.selectedThreadID == threadID,
               let settings = session.threadSettings {
                let agent = session.threads.first { $0.id == threadID }?.agentName ?? "Zed Agent"
                Button {
                    composerFocused = false
                    showingModelControls = true
                } label: {
                    ModelSummary(agent: agent, settings: settings, updating: session.updatingModel)
                }.buttonStyle(.plain).padding(.horizontal, 12)
                    .accessibilityIdentifier("composer-model-settings")
            }
            attachmentTray
            if session.pending != nil {
                DeliveryReview()
            } else if !session.delivery.isEmpty && session.state != .live {
                Text(session.delivery).font(.caption).foregroundStyle(ZLTheme.muted)
            }
            if session.draft.hasPrefix("/"), session.draft != dismissedSlashDraft, !session.draft.contains(where: { $0.isWhitespace }) {
                NativeSlashSuggestions(commands: session.commands, query: String(session.draft.dropFirst())) { command in
                    session.insertCommand(command); dismissedSlashDraft = session.draft
                    if let composerScope { composerLibrary.recordChoice(command.name, in: composerScope) }
                }.task { await session.refreshCommands() }
            }
            VStack(alignment: .leading, spacing: 0) {
                composerTextField
                if composerFocused { Hairline().padding(.horizontal, 8) }
                HStack(spacing: 2) {
                    Menu {
                        Section("Add to message") {
                            Button("Shared items", systemImage: "tray.and.arrow.down") {
                                composerFocused = false
                                showingSharedItems = true
                            }.accessibilityIdentifier("shared-items").disabled(session.demoPreview)
                            Button("Photo library", systemImage: "photo") { choosePhoto() }.disabled(!canPickPhoto)
                            Button("Image from Files", systemImage: "folder") {
                                if preparePhoto() { choosingImageFile = true }
                            }.disabled(!canPickPhoto)
                            Button("Paste image from phone", systemImage: "doc.on.clipboard") {
                                choosePhoto(paste: true)
                            }.disabled(!canPickPhoto)
                            .accessibilityIdentifier("paste-phone-image")
                            Button("Paste text from phone", systemImage: "text.alignleft") {
                                _ = appendToDraft(UIPasteboard.general.string ?? "")
                            }
                            .accessibilityIdentifier("paste-phone-text")
                            Button("Paste text from desktop", systemImage: "doc.on.doc") {
                                composerFocused = false; showingRemoteClipboard = true
                            }
                            Button("Project context", systemImage: "folder.badge.plus") {
                                composerFocused = false; contextInitialTab = .files; showingContext = true
                            }
                        }
                        Section("Draft tools") {
                            if composerFocused, session.threadSettings != nil {
                                Button("Agent settings", systemImage: "slider.horizontal.3") {
                                    composerFocused = false
                                    showingModelControls = true
                                }
                            }
                            Button("Slash commands", systemImage: "terminal") {
                                composerFocused = false; showingCommands = true
                            }
                            Button("Saved prompts", systemImage: "bookmark") {
                                composerFocused = false; promptScope = composerScope
                            }
                            .disabled(composerScope == nil)
                            .accessibilityIdentifier("saved-prompts")
                        }
                        if !availablePinnedCommands.isEmpty {
                            Section("Pinned commands") {
                                ForEach(availablePinnedCommands.prefix(4)) { command in
                                    Button("/\(command.name)", systemImage: "pin") {
                                        chooseSlashCommand(command, fromSheet: false)
                                    }
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "plus").font(.title3).frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Add to message or choose a slash command")
                    .accessibilityIdentifier("composer-add")
                    if !session.readOnly {
                        Button { choosePhoto() } label: {
                            Image(systemName: "photo").frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).disabled(!canPickPhoto)
                        .accessibilityLabel("Add image").accessibilityIdentifier("composer-add-image")
                    }
                    VoiceDraftButton(text: $session.draft, scope: "\(session.profile?.id.uuidString ?? "").\(session.targetID ?? "").\(session.instanceID ?? "").\(session.epoch ?? "").\(session.selectedThreadID ?? "")")
                    Spacer(minLength: 0)
                    composerActions
                }.padding(.horizontal, 4)
            }
            .padding(5)
            .background(ZLTheme.surface, in: RoundedRectangle(cornerRadius: 15))
            .overlay(RoundedRectangle(cornerRadius: 15).stroke(composerFocused ? ZLTheme.focus : ZLTheme.line, lineWidth: 1)
                .allowsHitTesting(false))
        }
        .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 6)
        .background(ZLTheme.background)
        .overlay(alignment: .top) { Hairline() }
    }

    private var isFollowUp: Bool {
        session.state == .live && session.snapshot?.threadID == threadID &&
            (session.snapshot?.isBusy == true || !session.queuedMessages.isEmpty)
    }

    private var composerTextField: some View {
        MessageEditor(text: $session.draft, focused: $composerFocused,
                      lines: heightClass == .compact ? 2 : 5) {
            choosePhoto(paste: true)
        }
        .id(session.operationScope)
        .dropDestination(for: DroppedPhoto.self) { photos, _ in
            guard photos.count == 1, let data = photos.first?.data else {
                session.attachmentError = "Drop one image at a time to review it."
                return false
            }
            guard preparePhoto() else { return false }
            reviewImported(scope: photoScope) { data }
            return true
        }
        .overlay(alignment: .topLeading) {
            if session.draft.isEmpty {
                Text(isFollowUp ? "Queue a follow-up…" : session.attachments.isEmpty ? "Message your agent…" : "Ask about the photo…")
                    .font(.body).foregroundStyle(ZLTheme.muted).lineLimit(1)
                    .padding(.top, 10).allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 10)
    }

    @ViewBuilder private var composerActions: some View {
        if session.canCancel {
            Button { Task { await session.cancelCurrentTurn() } } label: {
                Image(systemName: "stop.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(ZLTheme.danger)
                    .frame(width: 32, height: 32)
                    .background(ZLTheme.danger.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(session.demoPreview)
            .accessibilityLabel("Stop current turn").accessibilityIdentifier("stop-current-turn")
        }
        Button {
            guard readyToSend else { return }
            let scope = session.operationScope
            if !isFollowUp { composerFocused = false }
            Task {
                guard scope == session.operationScope else { return }
                await session.send()
            }
        } label: {
            Group {
                if isFollowUp {
                    ViewThatFits(in: .horizontal) {
                        Label("Queue", systemImage: "text.badge.plus")
                            .font(.subheadline.weight(.semibold)).fixedSize()
                            .padding(.horizontal, 10)
                        Image(systemName: "text.badge.plus").font(.headline)
                    }
                } else {
                    Image(systemName: "arrow.up").font(.headline)
                }
            }
            .frame(minWidth: 38, minHeight: 36)
            .foregroundStyle(readyToSend ? ZLTheme.background : ZLTheme.muted)
            .background(readyToSend ? ZLTheme.focus : ZLTheme.raised, in: RoundedRectangle(cornerRadius: 10))
            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!readyToSend)
        .accessibilityLabel(isFollowUp ? "Queue follow-up" : "Send")
        .accessibilityHint(isFollowUp ? "Adds a message without stopping the current turn" : "Send this message to desktop Zed")
        .accessibilityIdentifier("send-prompt")
    }

    private func waitingForUser(_ snapshot: ThreadSnapshot) -> Bool {
        !snapshot.pendingApprovals.isEmpty || !session.elicitations.isEmpty || session.liveActivity.isWaitingForApproval
    }

    private func agentProgress(_ snapshot: ThreadSnapshot) -> some View {
        let waiting = waitingForUser(snapshot)
        let activity = session.liveActivity
        let working = !waiting && activity.phase != "paused_tool"
        let workingLabel = activity.phase == "responding" || !activity.isWorking ? "Working" : activity.displayText
        let label = waiting ? "Waiting for you" : workingLabel
        return HStack(spacing: 5) {
            Image(systemName: waiting ? "hand.raised.fill" : working ? "circle.fill" : "pause.circle")
                .imageScale(.small)
                .foregroundStyle(waiting ? ZLTheme.warning : ZLTheme.focus)
                .symbolEffect(.pulse, isActive: working && !reduceMotion)
                .accessibilityHidden(true)
            Text(label).foregroundStyle(ZLTheme.muted).lineLimit(1)
        }
        .font(.caption2)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("agent-working-indicator")
    }

    @discardableResult private func appendToDraft(_ text: String) -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            session.reportIssue("No text is available to paste into this message.")
            return false
        }
        let separator = session.draft.isEmpty ? "" : "\n"
        guard (session.draft + separator + text).utf8.count <= 16_384,
              !text.unicodeScalars.contains(where: {
                  ($0.value < 32 && $0.value != 9 && $0.value != 10 && $0.value != 13) || $0.value == 127
              }) else {
            session.reportIssue("Use plain text up to 16 KiB without control characters.")
            return false
        }
        let current = session.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !session.commands.contains(where: { $0.execution == "local" && current == "/" + $0.name }) else {
            session.reportIssue("Run the local slash command separately before adding prompt text.")
            return false
        }
        session.draft += separator + text
        composerFocused = true
        return true
    }

    private func chooseSlashCommand(_ command: NativeCommand, fromSheet: Bool) {
        guard let composerScope,
              session.commands.contains(where: { $0.name == command.name }) else {
            session.reportIssue("This command is no longer available in the selected Zed thread.")
            return
        }
        let current = session.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if current.isEmpty || current.hasPrefix("/") && !current.contains(where: \.isWhitespace) {
            session.insertCommand(command)
            dismissedSlashDraft = session.draft
            composerLibrary.recordChoice(command.name, in: composerScope)
            if fromSheet { focusComposerAfterCommand = true }
            else { composerFocused = true }
        } else {
            pendingCommandReplacement = command
            if !fromSheet { showingCommandReplacement = true }
        }
    }

}

private struct DeliveryReview: View {
    @EnvironmentObject private var session: SessionManager
    @State private var clearID: String?

    var body: some View {
        if let pending = session.pending {
            VStack(alignment: .leading, spacing: 2) {
                if session.sending {
                    ProgressView("Sending to desktop Zed…")
                } else {
                    if session.selectedThreadID != pending.threadID {
                        let title = session.threads.first(where: { $0.id == pending.threadID })?.title ?? "another session"
                        Text("Pending message in \(title)").fontWeight(.medium)
                    }
                    Text(session.delivery).foregroundStyle(ZLTheme.warning)
                        .accessibilityIdentifier("delivery-status")
                    HStack(spacing: 16) {
                        if session.state == .live, session.instanceID == pending.instanceID, session.epoch == pending.epoch {
                            Button("Check status") { Task { await session.reconcilePending() } }
                                .accessibilityIdentifier("check-request-status")
                        }
                        if session.canRetryPending {
                            Button("Retry same request") { Task { await session.retryPending(requestID: pending.id) } }
                                .accessibilityIdentifier("retry-same-request")
                        }
                        Spacer(minLength: 0)
                        Button("Clear", role: .destructive) { clearID = pending.id }
                    }
                    .frame(minHeight: 44)
                }
            }
            .font(.footnote)
            .confirmationDialog("Clear uncertain delivery?", isPresented: Binding(
                get: { clearID != nil }, set: { if !$0 { clearID = nil } }
            ), presenting: clearID) { id in
                Button("Clear locally", role: .destructive) { session.clearPending(requestID: id) }
            } message: { _ in
                Text("Check desktop Zed first. Clearing this record leaves the native turn running. Sending again could duplicate your message.")
            }
        }
    }
}

private struct NativeQueueView: View {
    @EnvironmentObject private var session: SessionManager
    @Environment(\.dismiss) private var dismiss
    let scope: [String]
    @State private var action: SessionManager.QueueAction?
    @State private var feedback: String?

    private var canClear: Bool {
        !session.readOnly && session.capabilities.contains("thread.queue.clear") &&
            session.queuedMessages.allSatisfy { $0.queueEntryID != nil }
    }

    private func submit(_ change: SessionManager.QueueAction) {
        feedback = nil
        Task {
            feedback = await session.updateQueue(change, scope: scope)
            if case .edit = change, feedback == nil, scope == session.operationScope { dismiss() }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if let feedback { Text(feedback).foregroundStyle(ZLTheme.warning) }
                if session.queuedMessages.isEmpty {
                    Label("No messages waiting", systemImage: "checkmark.circle")
                } else {
                    Section("Waiting in desktop Zed") {
                        ForEach(session.queuedMessages) { entry in
                            VStack(alignment: .leading, spacing: 6) {
                                if entry == session.queuedMessages.first {
                                    Label("Up next", systemImage: "arrow.turn.up.right")
                                        .font(.caption.bold()).foregroundStyle(ZLTheme.focus)
                                }
                                Text(entry.preview).fixedSize(horizontal: false, vertical: true)
                                if entry.steer { Label("Steer", systemImage: "arrow.turn.up.right").font(.caption) }
                                if entry.originalRequestID != nil {
                                    Text("From this device").font(.caption).foregroundStyle(.secondary)
                                    if session.editableMessage(entry) != nil {
                                        Button("Move to draft", systemImage: "square.and.pencil") { action = .edit(entry) }
                                            .buttonStyle(.borderless).frame(minHeight: 44)
                                    }
                                    HStack(spacing: 20) {
                                        if !session.readOnly, session.capabilities.contains("thread.queue.prioritize"),
                                           entry.canRunNext(in: session.queuedMessages) {
                                            Button("Run next", systemImage: "arrow.up.to.line") {
                                                submit(.prioritize(entry, session.queuedMessages))
                                            }
                                            .buttonStyle(.borderless).frame(minHeight: 44)
                                            .accessibilityHint("Moves this message first without stopping the current turn")
                                        }
                                        if !session.readOnly, entry.queueEntryID != nil,
                                           session.capabilities.contains("thread.queue.remove") {
                                            Button("Remove", role: .destructive) { action = .remove(entry) }
                                                .buttonStyle(.borderless).frame(minHeight: 44)
                                                .accessibilityLabel("Remove \(String(entry.preview.prefix(60))) from queue")
                                        }
                                    }
                                }
                            }
                        }
                    }
                    if canClear {
                        Section {
                            Button("Clear all queued messages", role: .destructive) {
                                action = .clear(session.queuedMessages)
                            }
                        }
                    }
                }
            }
            .disabled(session.changingQueue)
            .interactiveDismissDisabled(session.changingQueue)
            .navigationTitle("Message queue").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if session.changingQueue { ProgressView() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.disabled(session.changingQueue)
                }
            }
            .confirmationDialog("Change the desktop queue?", isPresented: Binding(
                get: { action != nil }, set: { if !$0 { action = nil } }
            ), presenting: action) { change in
                switch change {
                case .prioritize:
                    EmptyView()
                case .edit:
                    Button("Remove and edit") { submit(change) }
                case .remove:
                    Button("Remove message", role: .destructive) { submit(change) }
                case .clear:
                    Button("Clear all", role: .destructive) { submit(change) }
                }
            } message: { change in
                switch change {
                case .prioritize: EmptyView()
                case .edit: Text("Remove this message from desktop Zed and restore its full text to your draft? Sending again will give it a new queue position.")
                case .remove(let entry): Text("Remove “\(String(entry.preview.prefix(100)))” from the queue?")
                case .clear(let entries): Text("This removes all \(entries.count) waiting messages, including those from the desktop and other devices. The running turn continues.")
                }
            }
        }
        .onChange(of: session.operationScope) { _, _ in dismiss() }
        .onChange(of: session.state) { _, state in if state != .live { dismiss() } }
    }
}

private struct ConversationSearchSheet: View {
    @EnvironmentObject private var session: SessionManager
    let threadID: String
    let onSelect: (Int) -> Void
    @State private var query = ""
    @State private var loadingHistory = false

    private var snapshot: ThreadSnapshot? {
        if let snapshot = session.snapshot, snapshot.threadID == threadID { return snapshot }
        return session.cachedConversation(threadID)?.displaySnapshot(visibleCount: 128)
    }

    private var matches: [Int] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let snapshot, needle.count >= 2 else { return [] }
        return Array(snapshot.entries.indices.filter {
            snapshot.entries[$0].localizedCaseInsensitiveContains(needle)
        }.prefix(100))
    }

    var body: some View {
        NavigationStack {
            List {
                if let snapshot {
                    Section {
                        Text("Searching messages \(snapshot.entries.isEmpty ? 0 : snapshot.entryStartIndex + 1)–\(snapshot.entryStartIndex + snapshot.entries.count) of \(snapshot.totalEntries). \(snapshot.hasOlderEntries ? "Load earlier messages below." : "All messages are loaded.")")
                            .font(.footnote).foregroundStyle(ZLTheme.muted)
                    }
                    if query.trimmingCharacters(in: .whitespacesAndNewlines).count < 2 {
                        Text("Enter at least two characters to search loaded messages.")
                            .foregroundStyle(ZLTheme.muted)
                    } else if matches.isEmpty {
                        ContentUnavailableView("No matches in loaded messages", systemImage: "magnifyingglass")
                    } else {
                        ForEach(matches, id: \.self) { offset in
                            Button {
                                onSelect(snapshot.entryStartIndex + offset)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Message \(snapshot.entryStartIndex + offset + 1)")
                                        .font(.caption.monospaced()).foregroundStyle(ZLTheme.muted)
                                    Text(snapshot.entries[offset]).lineLimit(3)
                                        .foregroundStyle(ZLTheme.ink)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }.accessibilityIdentifier("conversation-search-result-\(snapshot.entryStartIndex + offset)")
                        }
                    }
                    if snapshot.hasOlderEntries && session.state == .live && session.selectedThreadID == threadID {
                        Button {
                            loadingHistory = true
                            Task {
                                await session.loadEarlierHistory()
                                loadingHistory = false
                            }
                        } label: {
                            if loadingHistory { ProgressView("Loading earlier messages…") }
                            else { Label("Load earlier messages", systemImage: "arrow.up.doc") }
                        }.disabled(loadingHistory).accessibilityIdentifier("search-earlier-messages")
                    }
                } else {
                    ContentUnavailableView("Conversation unavailable", systemImage: "bubble.left")
                }
            }
            .searchable(text: $query, prompt: "Search messages")
            .navigationTitle("Find in conversation")
            .navigationBarTitleDisplayMode(.inline)
            .accessibilityIdentifier("conversation-search")
        }
    }
}

private struct ToolOutputReader: View {
    let call: String
    let scope: [String]
    @EnvironmentObject private var session: SessionManager
    @State private var output: String?
    @State private var loading = false
    @State private var failed = false

    var body: some View {
        if let output {
            DisclosureGroup("Tool output") {
                Text(verbatim: output.isEmpty ? "No text output" : output)
                    .font(.caption.monospaced()).textSelection(.enabled)
            }
        } else {
            Button(loading ? "Loading…" : failed ? "Retry loading output" : "Load tool output") {
                loading = true
                Task {
                    defer { loading = false }
                    do { output = try await session.toolOutput(call, scope: scope) }
                    catch { failed = true }
                }
            }.disabled(loading).frame(minHeight: 44)
        }
    }
}

private extension NativeEditReview {
    var summary: String {
        changedFiles == 0 && undoToken != nil ? "Undo rejected edits" : "Review edits · \(changedFiles) \(changedFiles == 1 ? "file" : "files") · +\(linesAdded) −\(linesRemoved)"
    }
}

private struct AgentEditDecisions: View {
    let review: NativeEditReview
    @EnvironmentObject private var session: SessionManager

    var body: some View {
        HStack {
            if review.changedFiles > 0 {
                Button("Reject all", role: .destructive) { Task { await session.resolveEditReview(review, action: "reject_all") } }
                Button("Keep all") { Task { await session.resolveEditReview(review, action: "keep_all") } }
            }
            if review.undoToken != nil {
                Button("Undo rejection") { Task { await session.resolveEditReview(review, action: "undo_reject") } }
            }
        }
        .buttonStyle(.bordered)
        .disabled(session.state != .live || !review.matches(session.snapshot) || !session.capabilities.contains("thread.edit_review.respond"))
    }
}

private enum WorkspaceTab: String, CaseIterable, Identifiable {
    case files = "Files", changes = "Changes", terminal = "Terminal", debug = "Debug", activity = "Activity", benchmarks = "Benchmarks"
    var id: String { rawValue }
}

private struct NativeContextSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: SessionManager
    @Environment(\.scenePhase) private var phase
    @State private var tab: WorkspaceTab
    @State private var showingTerminal = false
    @State private var activityExpanded = true
    @State private var selectedDiffLine: Int? = nil

    init(initialTab: WorkspaceTab = .files) { _tab = State(initialValue: initialTab) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                SessionIssueBanner()
                if session.workspaceLoading { ProgressView().controlSize(.small).accessibilityLabel("Loading workspace") }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(WorkspaceTab.allCases) { item in
                            Button {
                                dismissZedLinkKeyboard()
                                if item == .terminal { showingTerminal = true }
                                else { tab = item }
                            } label: {
                                ZLChoice(title: item.rawValue, selected: tab == item)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(tab == item ? .isSelected : [])
                            .accessibilityIdentifier("workspace-" + item.rawValue.lowercased())
                        }
                    }.padding(.horizontal, 8)
                }
                Hairline()
                Group {
                    switch tab {
                    case .files:
                        if session.capabilities.contains("project.files") {
                            ProjectFileBrowser()
                        } else {
                            ContentUnavailableView("Files unavailable", systemImage: "folder", description: Text("Enable project file access in desktop ZedLink settings."))
                        }
                    case .changes:
                        changes
                    case .terminal:
                        Button("Open terminal") { showingTerminal = true }
                    case .debug:
                        debugger
                    case .benchmarks:
                        BenchmarkView { dismiss() }
                    case .activity:
                        ScrollView {
                            if let snapshot = session.snapshot {
                                VStack(spacing: 12) {
                                    SessionOverview(snapshot: snapshot)
                                    ActivityPanel(snapshot: snapshot, expanded: $activityExpanded)
                                }.padding(12)
                            } else {
                                ContentUnavailableView("No activity", systemImage: "clock")
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(ZLTheme.background)
            .navigationTitle("Workspace").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismissZedLinkKeyboard(); dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Close workspace").accessibilityIdentifier("close-workspace")
                }
            }
            .task(id: tab) {
                guard tab != .terminal, tab != .benchmarks else { return }
                let scope = session.operationScope
                await session.loadProjectContext(page: WorkspacePage(rawValue: tab.rawValue.lowercased()))
                if !Task.isCancelled, scope == session.operationScope, tab == .changes, session.editReview != nil,
                   !session.changes.isEmpty, session.diffContent.isEmpty {
                    await session.loadDiff()
                }
            }
            .task(id: phase == .active && tab == .debug && session.state == .live && !showingTerminal) {
                guard phase == .active, tab == .debug, session.state == .live, !showingTerminal else { return }
                let scope = session.operationScope
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(5)) } catch { return }
                    guard scope == session.operationScope, session.capabilities.contains("debugger.snapshot") else { return }
                    await session.loadProjectContext(page: .debug, backgroundRefresh: true)
                }
            }
            .onChange(of: session.changesRevision) { _, _ in selectedDiffLine = nil }
            .fullScreenCover(isPresented: $showingTerminal) { NativeTerminalScreen() }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private var changes: some View {
        let diffIndex = ReviewIndex(session.diffContent)
        return VStack(spacing: 0) {
            if session.state == .live, let review = session.editReview {
                VStack(alignment: .leading, spacing: 4) {
                    Text(review.summary).font(.subheadline.weight(.semibold))
                    AgentEditDecisions(review: review)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12)
            }
            HStack {
                WorkspaceActions()
                Button("Refresh diff") { Task { await session.loadDiff() } }
                    .disabled(session.state != .live || !session.capabilities.contains("changes.diff") || session.changesRevision == nil || session.diffLoading)
                Spacer()
                Text("Working tree · \(session.changes.count) files").font(.caption.monospaced()).foregroundStyle(ZLTheme.muted)
            }.padding(12)
            if !session.changes.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(session.changes) { change in
                            let section = diffIndex.sections.first { $0.title == change.id }
                            let nextStart = section.flatMap { match in diffIndex.sections.first { $0.id > match.id }?.id } ?? (diffIndex.lines.count + 1)
                            let loadedLines = section.map { match in diffIndex.lines.filter { $0.id >= match.id && $0.id < nextStart } } ?? []
                            let added = loadedLines.filter { $0.kind == .added }.count
                            let removed = loadedLines.filter { $0.kind == .removed }.count
                            HStack(spacing: 8) {
                                Button {
                                    selectedDiffLine = section?.id
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(change.id).font(.footnote.monospaced()).lineLimit(2)
                                        Text("\(change.status) · \(change.staging)" + (section == nil ? "" : " · +\(added) −\(removed) in loaded diff"))
                                            .font(.caption).foregroundStyle(ZLTheme.muted)
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                }.buttonStyle(.plain).disabled(section == nil)
                                Button(change.staging == "staged" ? "Unstage" : "Stage") { Task { await session.mutateChange(change) } }
                                    .font(.caption).disabled(session.state != .live || !session.capabilities.contains(change.staging == "staged" ? "changes.unstage" : "changes.stage"))
                            }.padding(.horizontal, 12).frame(minHeight: 52)
                            Hairline()
                        }
                    }
                }.frame(maxHeight: 188)
            }
            if session.diffLoading { ProgressView("Loading diff…").frame(maxHeight: .infinity) }
            else if !session.capabilities.contains("changes.snapshot") {
                ContentUnavailableView("Changes unavailable", systemImage: "lock")
            } else if session.changes.isEmpty {
                ContentUnavailableView("No working tree changes", systemImage: "checkmark.circle")
            } else if session.diffContent.isEmpty {
                ContentUnavailableView("Review changes", systemImage: "doc.text", description: Text("Choose Refresh diff to load the current native revision."))
            } else {
                CodeReviewView(content: session.diffContent, title: "Changes", diff: true, truncated: session.diffTruncated, initialLine: selectedDiffLine)
                    .id(selectedDiffLine)
            }
        }
    }

    private var debugger: some View {
        List {
                DebugOverview().listRowBackground(ZLTheme.surface)
                Section("Launch configurations") {
                    if !session.capabilities.contains("debugger.catalog") {
                        Text("Enable Start Configured Debuggers in desktop ZedLink settings.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else if session.debuggerCatalog.isEmpty {
                        Text("No configured Zed debuggers are available for this project.").foregroundStyle(.secondary)
                    }
                    ForEach(session.debuggerCatalog) { scenario in
                        Button {
                            Task { await session.launchDebugger(scenario) }
                        } label: {
                            HStack(spacing: 12) {
                                ZLGlyph(symbol: "play.fill", tint: ZLTheme.healthy)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(scenario.label).font(.headline).foregroundStyle(ZLTheme.ink)
                                    Text("\(scenario.adapter) · \(scenario.source)").font(.caption.monospaced()).foregroundStyle(ZLTheme.muted)
                                }
                            }.frame(minHeight: 48)
                            .accessibilityHint("Launch this configuration in desktop Zed")
                        }
                        .disabled(session.readOnly || session.state != .live || !session.capabilities.contains("debugger.launch"))
                    }
                }
                Section("Sessions & threads") {
                    if !session.capabilities.contains("debugger.snapshot") {
                        Text("Enable View Debugger Sessions in desktop ZedLink settings.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else if session.debuggerSessions.isEmpty {
                        Text("No debugger session is running in this Zed project.").foregroundStyle(.secondary)
                    }
                    ForEach(session.debuggerSessions) { debugger in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(debugger.label).font(.headline)
                                    Text("\(debugger.adapter) · \(debugger.terminated ? "Ended" : "Active") · \(debugger.threads.count) threads")
                                        .font(.caption.monospaced()).foregroundStyle(ZLTheme.muted)
                                }
                                Spacer()
                                if !debugger.terminated {
                                    Menu("Session") {
                                        if debugger.canRestart {
                                            Button("Restart") { Task { await session.controlDebugger(debugger, action: "restart") } }
                                        }
                                        Button("Stop", role: .destructive) { Task { await session.controlDebugger(debugger, action: "stop") } }
                                    }.disabled(session.readOnly || session.state != .live || !session.capabilities.contains("debugger.control"))
                                }
                            }
                            if debugger.threads.isEmpty { Text("No threads reported by the adapter.").font(.footnote).foregroundStyle(ZLTheme.muted) }
                            ForEach(debugger.threads) { thread in
                                Hairline()
                                HStack {
                                    Image(systemName: thread.status == "stopped" ? "pause.fill" : "circle.fill")
                                        .font(.caption2).foregroundStyle(thread.status == "stopped" ? ZLTheme.warning : ZLTheme.focus)
                                    VStack(alignment: .leading) {
                                        Text(thread.name)
                                        Text("#\(thread.id) · \(thread.status.capitalized)").font(.caption.monospaced()).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Menu("Controls") {
                                        if thread.status == "running" {
                                            Button("Pause") { Task { await session.controlDebugger(debugger, action: "pause", thread: thread) } }
                                        } else if thread.status == "stopped" {
                                            Button("Continue") { Task { await session.controlDebugger(debugger, action: "continue", thread: thread) } }
                                            Button("Step over") { Task { await session.controlDebugger(debugger, action: "step_over", thread: thread) } }
                                            Button("Step into") { Task { await session.controlDebugger(debugger, action: "step_in", thread: thread) } }
                                            Button("Step out") { Task { await session.controlDebugger(debugger, action: "step_out", thread: thread) } }
                                            if debugger.canStepBack {
                                                Button("Step back") { Task { await session.controlDebugger(debugger, action: "step_back", thread: thread) } }
                                            }
                                        }
                                    }.disabled(debugger.terminated || session.readOnly || session.state != .live || !session.capabilities.contains("debugger.control") || !["running", "stopped"].contains(thread.status))
                                }
                            }
                        }.padding(.vertical, 6)
                    }
                }
        }.zlGroupedList()
            .refreshable { await session.loadProjectContext(page: .debug) }
    }
}

private struct ActivityPanel: View {
    @EnvironmentObject private var session: SessionManager
    let snapshot: ThreadSnapshot
    @Binding var expanded: Bool

    private var items: [NativeEntryPresentation] {
        snapshot.activityEntries.enumerated().map { NativeEntryPresentation($0.element, index: $0.offset) }
    }
    private var reasoning: [String] { items.flatMap(\.reasoning) }
    private var tools: [NativeEntryPresentation] { items.filter { $0.kind == .tool } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.easeInOut(duration: 0.16)) { expanded.toggle() } } label: {
                HStack(spacing: 8) {
                    Image(systemName: snapshot.isBusy ? "waveform" : "clock.arrow.circlepath")
                        .foregroundStyle(snapshot.isBusy ? ZLTheme.focus : ZLTheme.muted)
                    Text(snapshot.isBusy ? session.liveActivity.displayText : "Recent activity").font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(session.state != .live ? "SAVED" : snapshot.isBusy ? "LIVE" : "RECENT").font(.caption2.monospaced())
                        .foregroundStyle(snapshot.isBusy ? ZLTheme.focus : ZLTheme.muted)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption)
                }
                .padding(11).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded {
                Hairline()
                VStack(alignment: .leading, spacing: 12) {
                    if reasoning.isEmpty && tools.isEmpty {
                        Text("Waiting for reasoning or tool activity shared by native Zed…")
                            .font(.footnote).foregroundStyle(ZLTheme.muted)
                    }
                    ForEach(Array(reasoning.enumerated()), id: \.offset) { _, value in
                        VStack(alignment: .leading, spacing: 5) {
                            SectionLabel("Reasoning shared by Zed")
                            NativeMarkdownView(markdown: value)
                        }
                    }
                    ForEach(tools) { tool in
                        HStack {
                            Image(systemName: "wrench.and.screwdriver")
                            Text(tool.toolName ?? "Zed tool").lineLimit(1)
                            Spacer()
                            Text(tool.toolStatus ?? "Updated").font(.caption.monospaced()).foregroundStyle(ZLTheme.muted)
                        }
                        .font(.footnote)
                    }
                    if snapshot.activityTruncated {
                        Text("Earlier activity is omitted from this live window.")
                            .font(.caption).foregroundStyle(ZLTheme.muted)
                    }
                }
                .padding(12)
            }
        }
        .background(ZLTheme.surface)
        .overlay(Rectangle().stroke(ZLTheme.line, lineWidth: 1))
        .accessibilityIdentifier("live-activity")
    }
}

/// Compare raw entries before parsing Markdown, so unchanged transcript rows stay idle while streaming.
struct NativeEntryView: View, Equatable {
    let markdown: String
    let index: Int
    let thinkingLive: Bool

    static func == (left: Self, right: Self) -> Bool {
        left.index == right.index && left.thinkingLive == right.thinkingLive && left.markdown == right.markdown
    }

    var body: some View {
        NativeMessageView(message: NativeEntryPresentation(markdown, index: index), thinkingLive: thinkingLive)
    }
}

struct NativeMessageView: View, Equatable {
    let message: NativeEntryPresentation
    let thinkingLive: Bool

    static func == (left: Self, right: Self) -> Bool {
        left.message == right.message && left.thinkingLive == right.thinkingLive
    }

    private var selectableText: String {
        ([message.body] + message.reasoning).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    @State private var copied = false

    private var copyMessageButton: some View {
        Button {
            UIPasteboard.general.string = message.kind == .assistant ? message.body : selectableText
            copied = true
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.subheadline).foregroundStyle(copied ? ZLTheme.healthy : ZLTheme.muted)
                .frame(minWidth: 44, minHeight: 44)
        }
        .task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(for: .seconds(2)); copied = false } catch {}
        }
        .buttonStyle(.plain)
        .accessibilityLabel(copied ? "Copied" : message.kind == .assistant ? "Copy reply" : "Copy entire message")
        .accessibilityIdentifier("copy-message-\(message.id)")
    }

    var body: some View { content }

    @ViewBuilder private var content: some View {
        switch message.kind {
        case .user:
            if !selectableText.isEmpty {
                HStack(alignment: .bottom, spacing: 4) {
                    Spacer(minLength: 16)
                    copyMessageButton
                    NativeMarkdownView(markdown: message.body)
                        .padding(.horizontal, 15).padding(.vertical, 11)
                        .background(ZLTheme.focus.opacity(0.13), in: RoundedRectangle(cornerRadius: 18))
                        .accessibilityLabel("You, " + message.body)
                }.padding(.horizontal, 16).padding(.vertical, 10)
            }
        case .tool:
            ToolMessageView(message: message, copyText: selectableText).padding(.horizontal, 14)
        default:
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 4) {
                    if message.kind == .assistant { ZLGlyph(symbol: "sparkles", size: 26) }
                    SectionLabel(message.label)
                    Spacer(minLength: 0)
                    if message.kind == .assistant && !message.body.isEmpty { ReadReplyButton(text: message.body) }
                    if !(message.kind == .assistant ? message.body : selectableText).isEmpty { copyMessageButton }
                }
                ForEach(Array(message.reasoning.enumerated()), id: \.offset) { _, thought in
                    ThinkingDisclosure(thought: thought, live: thinkingLive)
                }
                if !message.body.isEmpty {
                    NativeMarkdownView(markdown: message.body)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct ThinkingDisclosure: View {
    let thought: String
    let live: Bool
    @State private var expanded: Bool

    init(thought: String, live: Bool) {
        self.thought = thought
        self.live = live
        _expanded = State(initialValue: live)
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            NativeMarkdownView(markdown: thought).padding(.top, 8)
        } label: {
            HStack(spacing: 7) {
                if live {
                    ProgressView().controlSize(.mini).tint(ZLTheme.focus)
                }
                Text(live ? "Thinking" : "Thinking · complete")
            }
        }
        .font(.footnote)
        .tint(ZLTheme.muted)
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .background(ZLTheme.surface)
        .overlay(alignment: .leading) { Rectangle().fill(ZLTheme.line).frame(width: 2) }
        .onChange(of: live) { _, active in if active { expanded = true } }
    }
}

private struct ToolMessageView: View {
    let message: NativeEntryPresentation
    let copyText: String
    @State private var expanded = false

    private var statusStyle: (symbol: String, color: Color) {
        switch message.toolStatus {
        case "Completed": ("checkmark.circle.fill", ZLTheme.healthy)
        case "In Progress", "InProgress": ("play.circle", ZLTheme.focus)
        case "Pending": ("clock", ZLTheme.muted)
        case "Waiting for confirmation": ("hand.raised", ZLTheme.warning)
        case "Paused": ("pause.circle", ZLTheme.warning)
        case "Failed": ("exclamationmark.circle.fill", ZLTheme.danger)
        case "Rejected", "Canceled": ("nosign", ZLTheme.muted)
        default: ("wrench", ZLTheme.muted)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 0) {
                Button { expanded.toggle() } label: {
                    HStack(spacing: 9) {
                        Image(systemName: statusStyle.symbol).foregroundStyle(statusStyle.color).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(message.toolName ?? "Zed tool").font(.subheadline.weight(.medium)).lineLimit(2)
                            Text(message.toolStatus ?? "Status unavailable")
                                .font(.caption).foregroundStyle(statusStyle.color)
                        }
                        Spacer()
                        Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).frame(maxWidth: .infinity, minHeight: 44)
                .accessibilityLabel([message.toolName ?? "Zed tool", message.toolStatus ?? "Status unavailable"].joined(separator: ", "))
                .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                .accessibilityHint(expanded ? "Hide tool output" : "Show tool output")
                if !copyText.isEmpty {
                    Button { UIPasteboard.general.string = copyText } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.caption).foregroundStyle(ZLTheme.muted)
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Copy entire message")
                    .accessibilityIdentifier("copy-message-\(message.id)")
                }
            }
            if expanded { NativeMarkdownView(markdown: message.body).padding(.bottom, 8) }
        }
        .padding(.leading, 12).padding(.trailing, 4).padding(.vertical, 6)
        .background(ZLTheme.surface, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(ZLTheme.line))
        .padding(.vertical, 3)
    }
}

struct NativeApprovalView: View {
    @EnvironmentObject private var session: SessionManager
    let approval: NativeApproval
    @State private var expanded = false
    @State private var showingOtherChoices = false

    private var oneTimeChoices: [NativeApprovalDecision] {
        guard approval.authorizationKind == "permission_grant" else { return [] }
        return approval.decisions.filter { $0.optionKind == "allow_once" || $0.optionKind == "reject_once" }
    }

    private var otherChoices: [NativeApprovalDecision] {
        approval.decisions.filter { !oneTimeChoices.contains($0) }
    }

    private var scopes: [String] {
        var seen = Set<String>()
        return otherChoices.compactMap { choice in
            guard choice.action != nil, seen.insert(choice.label).inserted else { return nil }
            return choice.label
        }
    }

    private var otherChoiceTitle: String {
        otherChoices.allSatisfy { $0.optionKind.hasSuffix("always") } ? "Remember a choice…" : "More choices…"
    }

    private func unavailable(_ choice: NativeApprovalDecision) -> Bool {
        session.state != .live || session.resolvingApprovals.contains(approval.id) ||
        !session.capabilities.contains("approval.respond") ||
        (approval.detailsTruncated && (!choice.isRejecting || approval.authorizationKind == "action_choice"))
    }

    private func decisionButton(_ choice: NativeApprovalDecision, title: String, primary: Bool = false) -> some View {
        Button {
            dismissZedLinkKeyboard()
            Task { await session.respond(to: approval, with: choice) }
        } label: {
            HStack(spacing: 7) {
                if approval.authorizationKind == "permission_grant" {
                    Image(systemName: choice.isRejecting ? "xmark" : "checkmark")
                        .font(.caption.weight(.bold))
                }
                Text(title).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(primary ? ZLTheme.background : ZLTheme.ink)
            .frame(maxWidth: .infinity, minHeight: 44)
            .padding(.horizontal, 6)
            .background(primary ? ZLTheme.ink : ZLTheme.raised, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(primary ? ZLTheme.ink : ZLTheme.line, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(unavailable(choice))
        .accessibilityLabel(approval.authorizationKind == "permission_grant" && choice.optionKind == "allow_once" ? "Allow once" : approval.authorizationKind == "permission_grant" && choice.optionKind == "reject_once" ? "Deny once" : choice.displayLabel)
        .accessibilityHint(choice.optionKind.hasSuffix("always") ? "Saves this permission choice in desktop Zed" : choice.optionKind.hasSuffix("once") ? "Applies to this request only" : "Choose this native Zed action")
        .accessibilityIdentifier("approval-choice-" + choice.id)
    }

    private var remainingChoices: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(scopes, id: \.self) { scope in
                VStack(alignment: .leading, spacing: 5) {
                    Text(scope).font(.footnote).foregroundStyle(ZLTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    VStack(spacing: 8) {
                        ForEach(otherChoices.filter { $0.label == scope && $0.action != nil }) { choice in
                            decisionButton(choice, title: choice.action == "allow" ? "Allow" : choice.action == "deny" ? "Deny" : choice.displayLabel)
                        }
                    }
                }
            }
            ForEach(otherChoices.filter { $0.action == nil }) { choice in
                decisionButton(choice, title: choice.displayLabel)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(approval.authorizationKind == "action_choice" ? "Action needed" : "Permission needed", systemImage: "hand.raised")
                .font(.footnote.weight(.semibold)).foregroundStyle(ZLTheme.warning)
            Text(approval.display)
                .font(.subheadline.weight(.medium))
                .lineLimit(expanded ? nil : 3)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            HStack(spacing: 10) {
                Text(approval.toolName).font(.caption.monospaced()).foregroundStyle(ZLTheme.muted)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button(expanded ? "Hide details" : "Review details", systemImage: expanded ? "chevron.up" : "chevron.down") {
                    expanded.toggle()
                }.font(.caption).frame(minHeight: 44)
            }
            if let input = approval.rawInput, expanded {
                ScrollView([.horizontal, .vertical]) {
                    Text(input).font(.caption.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 160)
                .padding(8).background(ZLTheme.raised, in: RoundedRectangle(cornerRadius: 8))
            }
            if approval.detailsTruncated {
                Label(approval.authorizationKind == "action_choice"
                      ? "Details are incomplete. Resolve this request in desktop Zed."
                      : "Details are incomplete. Allow is unavailable until the full request can be reviewed.",
                      systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(ZLTheme.warning)
            }
            if session.resolvingApprovals.contains(approval.id) { ProgressView("Sending decision…") }
            if approval.decisions.isEmpty {
                Text("Update patched Zed to resolve this request remotely.")
                    .font(.caption2).foregroundStyle(ZLTheme.muted)
            } else {
                if !oneTimeChoices.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            ForEach(oneTimeChoices) { choice in
                                decisionButton(choice,
                                               title: choice.isRejecting ? "Deny once" : "Allow once",
                                               primary: !choice.isRejecting)
                                    .frame(minWidth: 140)
                            }
                        }
                        VStack(spacing: 8) {
                            ForEach(oneTimeChoices) { choice in
                                decisionButton(choice,
                                               title: choice.isRejecting ? "Deny once" : "Allow once",
                                               primary: !choice.isRejecting)
                            }
                        }
                    }
                }
                if !otherChoices.isEmpty {
                    if oneTimeChoices.isEmpty {
                        remainingChoices
                    } else {
                        DisclosureGroup(isExpanded: $showingOtherChoices) {
                            remainingChoices.padding(.top, 7)
                        } label: {
                            Text(otherChoiceTitle)
                                .font(.footnote.weight(.medium))
                                .frame(minHeight: 44, alignment: .leading)
                        }
                        .tint(ZLTheme.ink)
                    }
                }
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(ZLTheme.surface, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(ZLTheme.line, lineWidth: 1))
        .accessibilityIdentifier("native-approval")
    }
}

private struct NativeElicitationView: View {
    @EnvironmentObject private var session: SessionManager
    let elicitation: NativeElicitation
    @State private var values: [String: String] = [:]
    @State private var selections: [String: Set<String>] = [:]
    @State private var validation = ""
    private var submitting: Bool { session.isRespondingToElicitation(elicitation.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("INPUT REQUESTED").font(.caption2.monospaced().weight(.semibold)).foregroundStyle(ZLTheme.warning)
            Text(elicitation.message).font(.subheadline.weight(.semibold))
            if let url = elicitation.url, let destination = URL(string: url) { Link("Open secure input page", destination: destination) }
            ForEach(elicitation.fields) { field in
                let title = field.title + (field.required ? " *" : "")
                if field.type == "boolean" {
                    Toggle(title, isOn: Binding(get: { ElicitationForm.value(field, values: values) == "true" }, set: { values[field.id] = $0 ? "true" : "false" }))
                } else if field.type == "array", !field.choices.isEmpty {
                    Text(title).font(.caption)
                    ForEach(field.choices, id: \.self) { choice in
                        Toggle(choice, isOn: Binding(get: { (selections[field.id] ?? ElicitationForm.arrayDefault(field)).contains(choice) }, set: { enabled in
                            var selected = selections[field.id] ?? ElicitationForm.arrayDefault(field)
                            if enabled { selected.insert(choice) } else { selected.remove(choice) }; selections[field.id] = selected
                        }))
                    }
                } else if !field.choices.isEmpty {
                    Picker(title, selection: Binding(get: { ElicitationForm.value(field, values: values) }, set: { values[field.id] = $0 })) {
                        if !field.required { Text("No value").tag("") }
                        ForEach(field.choices, id: \.self) { Text($0).tag($0) }
                    }
                } else {
                    TextField(title, text: Binding(get: { ElicitationForm.value(field, values: values) }, set: { values[field.id] = $0 }))
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .padding(8).overlay(Rectangle().stroke(ZLTheme.line))
                    if field.type == "array" { Text("Separate values with commas.").font(.caption) }
                }
            }.disabled(submitting)
            if !validation.isEmpty { Text(validation).font(.caption).foregroundStyle(ZLTheme.danger) }
            if submitting { ProgressView("Submitting response…") }
            VStack(spacing: 8) {
                Button(role: .destructive) {
                    dismissZedLinkKeyboard()
                    Task { await session.respondToElicitation(elicitation, action: "decline") }
                } label: { Text("Decline").frame(maxWidth: .infinity, minHeight: 44) }
                    .buttonStyle(.bordered)
                Button {
                    do {
                        let content = try ElicitationForm.content(elicitation.fields, values: values, selections: selections)
                        validation = ""; dismissZedLinkKeyboard()
                        Task { await session.respondToElicitation(elicitation, action: "accept", content: content) }
                    } catch { validation = error.localizedDescription }
                } label: { Text("Submit").frame(maxWidth: .infinity, minHeight: 44) }
                    .buttonStyle(ZLPrimaryButtonStyle())
            }.disabled(session.state != .live || submitting || !session.capabilities.contains("elicitation.respond"))
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(ZLTheme.surface).overlay(Rectangle().stroke(ZLTheme.warning.opacity(0.5)))
    }
}

@MainActor private struct SlashCommandPicker: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: SessionManager
    @ObservedObject var library: ComposerLibrary
    let scope: ComposerScope?
    let choose: (NativeCommand) -> Void
    @State private var search = ""
    @State private var category = "All"

    private var categories: [String] {
        ["All"] + Array(Set(session.commands.map(\.category))).sorted()
    }

    private var commands: [NativeCommand] {
        session.commands.filter { command in
            (category == "All" || command.category == category) &&
                (search.isEmpty || command.name.localizedCaseInsensitiveContains(search) ||
                 command.description.localizedCaseInsensitiveContains(search) ||
                 command.inputHint?.localizedCaseInsensitiveContains(search) == true)
        }
    }

    private var pinnedCommands: [NativeCommand] {
        guard let scope else { return [] }
        return library.pinned(in: scope).compactMap { name in commands.first(where: { $0.name == name }) }
    }

    private var recentCommands: [NativeCommand] {
        guard let scope else { return [] }
        let pinned = Set(pinnedCommands.map(\.name))
        return library.recent(in: scope).compactMap { name in
            pinned.contains(name) ? nil : commands.first(where: { $0.name == name })
        }
    }

    private var otherCommands: [NativeCommand] {
        let highlighted = Set((pinnedCommands + recentCommands).map(\.name))
        return commands.filter { !highlighted.contains($0.name) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("These commands come from the selected Zed Agent thread. Choose one for your draft, or pin it for quick access in +.")
                        .font(.footnote).foregroundStyle(ZLTheme.muted)
                    if categories.count > 2 {
                        Picker("Category", selection: $category) {
                            ForEach(categories, id: \.self) { Text($0).tag($0) }
                        }
                        .pickerStyle(.menu)
                    }
                }
                if commands.isEmpty {
                    Section("Slash commands") {
                        Text(session.commands.isEmpty
                             ? "No slash commands are advertised by this thread. Reconnect or refresh to check again."
                             : "No commands match this search or category.")
                            .foregroundStyle(ZLTheme.muted)
                    }
                }
                if !pinnedCommands.isEmpty {
                    Section("Pinned") {
                        ForEach(pinnedCommands) { command in commandRow(command) }
                    }
                }
                if !recentCommands.isEmpty {
                    Section("Recently chosen") {
                        ForEach(recentCommands) { command in commandRow(command) }
                    }
                }
                if !otherCommands.isEmpty {
                    Section("All commands") {
                        ForEach(otherCommands) { command in commandRow(command) }
                    }
                }
            }
            .listStyle(.plain).scrollContentBackground(.hidden).background(ZLTheme.background)
            .searchable(text: $search, prompt: "Search slash commands")
            .task { await session.refreshCommands() }
            .navigationTitle("Slash commands")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { Task { await session.refreshCommands() } } label: { Image(systemName: "arrow.clockwise") }
                        .accessibilityLabel("Refresh slash commands")
                }
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func commandRow(_ command: NativeCommand) -> some View {
        HStack(spacing: 8) {
            Button {
                choose(command)
                dismiss()
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("/\(command.name)").font(.body.monospaced().weight(.semibold))
                        Spacer()
                        Text(command.category.uppercased()).font(.caption2.monospaced())
                            .foregroundStyle(ZLTheme.muted)
                    }
                    Text(command.description).font(.footnote).foregroundStyle(.secondary)
                    if let hint = command.inputHint {
                        Text(hint).font(.caption.monospaced()).foregroundStyle(ZLTheme.muted)
                    }
                    if let warning = command.warning {
                        Text(warning).font(.caption).foregroundStyle(ZLTheme.warning)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("slash-command-\(command.name)")
            if let scope {
                let isPinned = library.pinned(in: scope).contains(command.name)
                Button { library.togglePin(command.name, in: scope) } label: {
                    Image(systemName: isPinned ? "pin.fill" : "pin")
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel(isPinned ? "Unpin /\(command.name)" : "Pin /\(command.name)")
                .accessibilityIdentifier("slash-pin-\(command.name)")
            }
        }
    }
}

struct NativeTerminalScreen: View {
    var closePanel: (() -> Void)? = nil
    @AppStorage("zedlink.terminalPalette") private var palette = TerminalPalette.oled
    @AppStorage("zedlink.terminalSwipe") private var swipe = true
    @AppStorage("zedlink.terminalDoubleTap") private var doubleTap = "focus"
    @State private var previewPage: RemoteImage?
    @State private var focusMode = UserDefaults.standard.bool(forKey: "zedlink.terminalStartFocused")
    private var immersive: Bool { focusMode && session.terminalSnapshot != nil && session.state == .live }
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: SessionManager
    @Environment(\.scenePhase) private var scenePhase
    @State private var sending = false
    @State private var followOutput = true
    @State private var searchOutput = false
    @AppStorage("zedlink.terminalWrap") private var wrapOutput = true
    @AppStorage("zedlink.terminalSize") private var size = 15
    @State private var showingClipboard = false
    @Environment(\.verticalSizeClass) private var terminalHeight
    @State private var keyboardFocused = false
    private var compactTyping: Bool { terminalHeight == .compact && keyboardFocused }
    @State private var input = ""
    @State private var loadedScope: [String] = []
    private var fontSize: CGFloat { CGFloat(min(24, max(12, size))) }

    private func draft(_ scope: [String]) -> Binding<String> {
        Binding(get: { loadedScope == scope ? input : "" }, set: { value in
            guard loadedScope == scope, session.terminalInputScope == scope else { return }
            input = value
            session.terminalDrafts[scope] = value.isEmpty ? nil : value
        })
    }

    var body: some View {
        terminalLayout
            .background(palette.background.ignoresSafeArea())
            .environment(\.colorScheme, .dark)
            .tint(palette.accent)
            .statusBarHidden(immersive && closePanel == nil)
            .onChange(of: keyboardFocused) { _, focused in
                if focused { followOutput = true }
            }
            .onChange(of: session.terminalInputScope, initial: true) { _, scope in
                restoreDraft(scope)
            }
            .task(id: session.operationScope + [scenePhase == .active && session.state == .live ? "ready" : "paused"]) {
                guard scenePhase == .active, session.state == .live, !session.demoPreview else { return }
                let scope = session.operationScope
                await session.loadProjectContext(page: .terminal)
                guard !Task.isCancelled, scope == session.operationScope else { return }
                // Never redirect input to another shell if the previous one closed or failed to load.
                if session.terminalSnapshot == nil, session.savedTerminalID == nil, let terminal = session.terminals.first {
                    await session.loadTerminal(terminal)
                }
            }
            .task(id: streamScope) {
                guard scenePhase == .active, !session.demoPreview else { return }
                await session.followTerminal()
            }
    }

    private var streamScope: [String] {
        let phase = scenePhase == .active ? "active" : "inactive"
        let access = session.state == .live && !session.readOnly ? "live" : "offline"
        return session.terminalInputScope + session.operationScope + [phase, access]
    }

    private func restoreDraft(_ scope: [String]) {
        keyboardFocused = false
        showingClipboard = false
        followOutput = true
        loadedScope = scope
        let key = "zedlink.terminalDraft." + scope.joined(separator: ".")
        input = session.terminalDrafts[scope] ?? UserDefaults.standard.string(forKey: key) ?? ""
        if !input.isEmpty { session.terminalDrafts[scope] = input }
        UserDefaults.standard.removeObject(forKey: key)
    }

    private var terminalLayout: some View {
        VStack(spacing: 0) {
            SessionIssueBanner()
            if !immersive && !compactTyping { terminalBar }
            if !immersive && session.terminals.count > 1 && !keyboardFocused { TerminalTabs() }
            terminalViewport
            // Measure only the area above the input controls when resizing the desktop grid.
            HStack(alignment: .bottom, spacing: 0) {
                if immersive { focusButton.padding(.bottom, 11) }
                composer
            }.background(palette.background)
        }
        .sheet(isPresented: $searchOutput) {
            TerminalSearch(output: session.terminalSnapshot?.content ?? "")
                .id(session.terminalInputScope)
        }
        .fullScreenCover(item: $previewPage) { ImageViewer(source: $0) }
        .sheet(isPresented: $showingClipboard) {
            let binding = draft(session.terminalInputScope)
            RemoteClipboardView { binding.wrappedValue = $0 }
        }
    }

    @ViewBuilder private var composer: some View {
        if session.capabilities.contains("terminal.input") && !session.readOnly {
            if session.terminalSnapshot != nil {
                let scope = session.terminalInputScope
                TerminalComposer(sending: $sending, focused: $keyboardFocused, input: draft(scope),
                                 scope: scope, pointSize: fontSize, immersive: immersive)
                    .id(scope)
                    .fixedSize(horizontal: false, vertical: true)
                    .background(palette.background)
            }
        } else { Text("Enable Send Terminal Input in desktop ZedLink settings.").font(.caption).padding(10) }
    }

    private var focusButton: some View {
        Button { focusMode.toggle() } label: {
            Image(systemName: immersive ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel(immersive ? "Show terminal controls" : "Hide terminal controls")
        .accessibilityIdentifier("terminal-focus-toggle")
        .keyboardShortcut("f", modifiers: [.command, .shift])
    }

    private var terminalBar: some View {
        HStack(spacing: 2) {
            Button {
                keyboardFocused = false
                dismissZedLinkKeyboard()
                if let closePanel { closePanel() } else { dismiss() }
            } label: { Image(systemName: "chevron.down").frame(width: 44, height: 44) }
            .accessibilityLabel("Close terminal view").accessibilityIdentifier("close-terminal")
            terminalSelector
            Spacer(minLength: 4)
            if session.demoPreview { Text("Demo").font(.caption) }
            else if session.state != .live { Text("Offline").font(.caption).foregroundStyle(ZLTheme.warning) }
            else if session.readOnly || !session.capabilities.contains("terminal.input") { Text("Read only").font(.caption) }
            else {
                Image(systemName: session.terminalStreaming ? "waveform" : "clock.arrow.circlepath")
                    .foregroundStyle(session.terminalStreaming ? ZLTheme.healthy : ZLTheme.muted)
                    .accessibilityLabel(session.terminalStreaming ? "Streaming output" : "Periodic refresh")
            }
            if session.terminalSnapshot != nil && session.state == .live { focusButton }
            terminalOptions
        }
        .padding(.horizontal, 4)
    }

    private var terminalSelector: some View {
        Menu {
            ForEach(Array(session.terminals.enumerated()), id: \.element.id) { index, terminal in
                Button {
                    keyboardFocused = false
                    Task { await session.loadTerminal(terminal) }
                } label: {
                    Label("\(index + 1). \(terminal.title)", systemImage: session.terminalSnapshot?.terminal.id == terminal.id ? "checkmark" : "terminal")
                }
            }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "terminal.fill").foregroundStyle(ZLTheme.focus)
                Text(session.terminalSnapshot?.terminal.title ?? "Choose terminal").lineLimit(1).font(.subheadline.bold())
                Image(systemName: "chevron.down").font(.caption)
            }.frame(minHeight: 44)
        }.disabled(sending || session.creatingTerminal)
    }

    private var terminalOptions: some View {
        Menu {
            if session.capabilities.contains("terminal.create") {
                Button("New terminal", systemImage: "plus") {
                    keyboardFocused = false
                    Task { await session.createTerminal() }
                }.disabled(session.creatingTerminal || session.state != .live || session.readOnly)
            }
            if session.terminalSnapshot?.terminal.taskState == "running" && session.capabilities.contains("task.stop") {
                Button("Stop task", role: .destructive) { Task { await session.stopTerminalTask() } }
                    .disabled(session.state != .live || session.readOnly)
            }
            Picker("Text size", selection: $size) {
                ForEach(TerminalDisplay.sizes, id: \.self) { value in
                    Text("\(value) pt").tag(value)
                }
            }
            Toggle("Wrap output", isOn: $wrapOutput)
            if session.capabilities.contains("page.preview"), !session.readOnly, session.state == .live {
                let pages = LocalPage.links(in: String((session.terminalSnapshot?.content ?? "").suffix(12000)))
                if !pages.isEmpty {
                    Menu("Desktop web previews") {
                        ForEach(pages, id: \.self) { page in
                            Button(page.absoluteString) {
                                keyboardFocused = false
                                previewPage = RemoteImage(scope: session.operationScope, location: .page(page))
                            }
                        }
                    }
                }
            }
            Button("Find in output", systemImage: "magnifyingglass") {
                keyboardFocused = false
                searchOutput = true
            }.disabled(session.terminalSnapshot == nil)
            if session.capabilities.contains("task.catalog") {
                Menu("Run configured task") {
                    ForEach(session.configuredTasks) { task in
                        Button(task.label) { Task { await session.runConfiguredTask(task) } }
                            .disabled(!session.capabilities.contains("task.run"))
                    }
                }
            }
            Button("Remote clipboard") { showingClipboard = true }
            Button("Recover session") { Task { await session.refresh(); await session.loadProjectContext(page: .terminal) } }
        } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44) }
        .accessibilityLabel("Terminal options")
    }

    private struct Viewport: Equatable {
        let scope: [String]
        let size: CGSize
        let fontSize: CGFloat
    }

    private func moveTerminal(_ drag: DragGesture.Value) {
        let distance = drag.translation
        guard swipe, wrapOutput, !sending, !session.creatingTerminal, session.state == .live,
              abs(distance.width) > 80, abs(distance.width) > abs(distance.height) * 2,
              let current = session.terminals.firstIndex(where: { $0.id == session.terminalSnapshot?.terminal.id }),
              session.terminals.count > 1 else { return }
        let index = (current + (distance.width < 0 ? 1 : -1) + session.terminals.count) % session.terminals.count
        let terminal = session.terminals[index]
        keyboardFocused = false
        Task { await session.loadTerminal(terminal) }
    }

    private var terminalViewport: some View {
        GeometryReader { geometry in
            let viewport = Viewport(scope: session.terminalInputScope, size: geometry.size, fontSize: fontSize)
            outputScrollView(size: geometry.size)
                .simultaneousGesture(DragGesture(minimumDistance: 50).onEnded(moveTerminal))
                .simultaneousGesture(TapGesture(count: 2).onEnded {
                    if doubleTap == "focus" { focusMode.toggle() }
                    if doubleTap == "latest" { followOutput = true }
                }, including: doubleTap == "off" ? .subviews : .all)
                .simultaneousGesture(MagnifyGesture().onEnded { value in
                    size = TerminalDisplay.zoom(size, scale: value.magnification)
                })
                .overlay(alignment: .bottomTrailing) {
                    if !followOutput {
                        Button("Latest", systemImage: "arrow.down") { followOutput = true }
                            .font(.caption.bold()).buttonStyle(.borderedProminent).padding(6)
                    }
                }
                .task(id: viewport) { await resize(viewport) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.background)
    }

    private func resize(_ viewport: Viewport) async {
        do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
        guard !Task.isCancelled, session.terminalInputScope == viewport.scope else { return }
        let font = UIFont.monospacedSystemFont(ofSize: viewport.fontSize, weight: .regular)
        let cell = ("M" as NSString).size(withAttributes: [.font: font]).width
        let columns = min(max(Int((viewport.size.width - 20) / max(cell, 1)), 24), 120)
        let rows = min(max(Int((viewport.size.height - 20) / ceil(font.lineHeight)), 8), 80)
        await session.resizeTerminal(columns: columns, rows: rows)
    }

    private func outputScrollView(size: CGSize) -> some View {
        let axes: Axis.Set = wrapOutput ? .vertical : [.horizontal, .vertical]
        return ScrollViewReader { reader in
            ScrollView(axes) {
                VStack(alignment: .leading, spacing: 0) {
                    terminalContents
                        .frame(width: wrapOutput ? max(0, size.width) : nil, alignment: .leading)
                    Color.clear.frame(height: 1).id("terminal-bottom")
                }
            }
            .background(palette.background)
            .foregroundStyle(palette.ink)
            .scrollDismissesKeyboard(.interactively)
            .simultaneousGesture(DragGesture().onChanged { _ in followOutput = false })
            .onChange(of: session.terminalSnapshot?.content) { _, _ in
                if followOutput { reader.scrollTo("terminal-bottom", anchor: .bottom) }
            }
            .onChange(of: followOutput) { _, follow in
                if follow { reader.scrollTo("terminal-bottom", anchor: .bottom) }
            }
            .onChange(of: size, initial: true) { _, _ in
                if followOutput { reader.scrollTo("terminal-bottom", anchor: .bottom) }
            }
        }
    }

    @ViewBuilder private var terminalContents: some View {
        if let snapshot = session.terminalSnapshot {
            TerminalOutput(snapshot: snapshot, size: fontSize)
                .equatable()
                .textSelection(.enabled)
                .fixedSize(horizontal: !wrapOutput, vertical: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(10)
        } else {
            ContentUnavailableView {
                Label("No terminal selected", systemImage: "terminal")
            } description: {
                if !session.terminals.isEmpty {
                    Text("Choose a terminal above to resume work.")
                } else {
                    Text(session.capabilities.contains("terminal.create") ? "Start a terminal in this Zed workspace." : "Open one in desktop Zed. Remote creation requires an updated bridge and terminal viewing/input permissions.")
                }
            } actions: {
                if session.capabilities.contains("terminal.create") {
                    Button(session.creatingTerminal ? "Starting terminal…" : "New terminal") { Task { await session.createTerminal() } }
                        .disabled(session.creatingTerminal || session.state != .live)
                }
            }
        }
    }
}

private struct TerminalOutput: View, Equatable {
    let snapshot: NativeTerminalSnapshot
    let size: CGFloat

    var body: some View {
        terminalText(snapshot, size: size)
            .font(.system(size: size, design: .monospaced))
    }
}

private let terminalFontRegistered: Bool = {
    guard let url = Bundle.main.url(forResource: "terminal-icons", withExtension: "ttf") else { return false }
    return CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
}()

func terminalColor(_ hex: String) -> Color? {
    guard hex.count == 7, hex.first == "#", let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
    return Color(red: Double((value >> 16) & 255) / 255, green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
}

private func terminalText(_ snapshot: NativeTerminalSnapshot?, size: CGFloat) -> Text {
    guard let snapshot else { return Text("") }
    var text = AttributedString()
    let runs = snapshot.styledRuns.isEmpty ? [NativeTerminalRun(text: snapshot.content, foreground: "", background: "", bold: false, italic: false, underline: false, dim: false)] : snapshot.styledRuns
    for run in runs {
        var segments: [(String, Bool)] = []
        for character in run.text {
            let scalar = character.unicodeScalars.first?.value ?? 0
            let icon = (0xe5fa...0xe6b7).contains(scalar) || (0xe700...0xe8ef).contains(scalar) || (0xf000...0xf2e0).contains(scalar) || (0xf400...0xf533).contains(scalar) || (0xf0001...0xf1af0).contains(scalar)
            if segments.last?.1 == icon {
                segments[segments.count - 1].0.append(character)
            } else { segments.append((String(character), icon)) }
        }
        for (segment, icon) in segments {
            var part = AttributedString(segment)
            var font = icon && terminalFontRegistered ? Font.custom("SymbolsNFM", size: size) : Font.system(size: size, design: .monospaced)
            if run.bold { font = font.bold() }
            if run.italic { font = font.italic() }
            part.font = font
            if let color = terminalColor(run.foreground) { part.foregroundColor = run.dim ? color.opacity(0.7) : color }
            if let color = terminalColor(run.background) { part.backgroundColor = color }
            if run.underline { part.underlineStyle = Text.LineStyle(pattern: .solid) }
            text += part
        }
    }
    return Text(text)
}
