import SwiftUI

struct WorkspaceOverview: View {
    @EnvironmentObject private var session: SessionManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if !session.overviewIssue.isEmpty {
                    Text(session.overviewIssue).foregroundStyle(ZLTheme.warning)
                }
                ForEach(session.targets) { target in
                    let selected = target.id == session.targetID && session.state == .live
                    let rows = selected ? session.threads : target.sessions
                    VStack(alignment: .leading, spacing: 6) {
                        Label { Text(target.displayName(in: session.targets)).font(.headline) } icon: {
                            ZLGlyph(symbol: "folder", tint: selected ? ZLTheme.focus : ZLTheme.muted)
                        }
                        if selected { Label("Selected project", systemImage: "checkmark.circle").foregroundStyle(.secondary) }
                        if target.stale && !selected {
                            Label("Last known state", systemImage: "clock")
                        } else if !target.available {
                            Label("Offline · check the Zed window", systemImage: "wifi.slash")
                        } else if let rows {
                            if rows.isEmpty {
                                Text("No shared sessions. Run /remote-control in Zed.")
                            } else {
                                let running = rows.filter { SessionActivity($0).running }.count
                                let attention = rows.filter { SessionActivity($0).attention }.count
                                Text("\(rows.count) shared · \(running) running · \(attention) need attention")
                            }
                        } else {
                            Label("Session list unavailable", systemImage: "arrow.clockwise")
                        }
                        if !selected && target.hasLiveIdentity && !session.demoPreview {
                            Button("Switch to project") {
                                Task {
                                    await session.selectTarget(target.id)
                                    if session.targetID == target.id && session.state == .live { dismiss() }
                                }
                            }.buttonStyle(.bordered).disabled(session.state == .connecting)
                        }
                        if let date = target.lastSync {
                            Text("Last sync \(date, style: .relative) ago").font(.caption).foregroundStyle(.secondary)
                        }
                    }.font(.subheadline)
                }
                if !session.issue.isEmpty { Text(session.issue).font(.footnote).foregroundStyle(ZLTheme.warning) }
                if !session.noticeInboxIssue.isEmpty { Text(session.noticeInboxIssue).font(.footnote) }
            }
            .zlGroupedList()
            .navigationTitle("Workspaces").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .refreshable { await session.refresh() }
        }
    }
}

struct AlertPreferencesView: View {
    @EnvironmentObject private var session: SessionManager
    @State var preferences: AlertPreferences

    var body: some View {
        Form {
            if session.supportsSnooze {
                Section {
                    TimelineView(.periodic(from: .now, by: 30)) { tick in
                        if let until = preferences.pausedUntil(at: tick.date) {
                            Label("Paused until \(until.formatted(date: .abbreviated, time: .shortened))", systemImage: "bell.slash")
                            Button("Resume alerts") { preferences.snooze = nil }
                        } else {
                            Menu("Pause alerts", systemImage: "bell.badge") {
                                Button("15 minutes") { preferences.pause(for: 15) }
                                Button("1 hour") { preferences.pause(for: 60) }
                                Button("8 hours") { preferences.pause(for: 480) }
                            }
                        }
                    }
                } footer: {
                    Text("Tap Save to apply to this device on this gateway. Includes approval requests. Events stay in Activity.")
                }
            }
            Section {
                Toggle("Requests and failures only", isOn: $preferences.attentionOnly)
                hour("Quiet from", selection: $preferences.quietStart)
                hour("Until", selection: $preferences.quietEnd)
            } footer: {
                Text("Hours use UTC. Set both hours equal to disable quiet hours. Silenced alerts remain in Activity.")
            }
            ForEach(session.targets) { target in
                let rows = target.id == session.targetID ? session.threads : (target.sessions ?? [])
                Section(target.displayName(in: session.targets)) {
                    mute("Mute workspace", key: [target.id, "workspace", ""])
                    ForEach(Set(rows.map(\.agentName)).sorted(), id: \.self) { agent in
                        mute("Mute \(agent)", key: [target.id, "agent", agent])
                    }
                    ForEach(rows) { thread in
                        mute(thread.title, key: [target.id, "thread", thread.id])
                    }
                }
            }
            if !preferences.muted.isEmpty {
                Button("Unmute all") { preferences.muted = [] }
            }
            if !session.noticeInboxIssue.isEmpty { Text(session.noticeInboxIssue) }
        }
        .navigationTitle("Alert preferences")
        .toolbar {
            Button("Save") {
                Task { await session.updateAlerts(preferences: preferences) }
            }.disabled(session.updatingAlerts || session.state != .live || session.alertPreferences == preferences)
        }
    }

    private func hour(_ label: String, selection: Binding<Int>) -> some View {
        Picker(label, selection: selection) {
            ForEach(0..<24, id: \.self) { hour in
                Text(String(format: "%02d:00", hour)).tag(hour)
            }
        }
    }

    private func mute(_ label: String, key: [String]) -> some View {
        Toggle(label, isOn: Binding(get: { preferences.muted.contains(key) }, set: { enabled in
            if enabled != preferences.muted.contains(key) { preferences.toggle(key) }
        }))
    }
}
