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
                    let rows = target.id == session.targetID ? session.threads : target.sessions
                    VStack(alignment: .leading, spacing: 6) {
                        Text(target.label).font(.headline)
                        if target.stale || session.state != .live {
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
                        if let date = target.lastSync {
                            Text("Last sync \(date, style: .relative) ago").font(.caption).foregroundStyle(.secondary)
                        }
                    }.font(.subheadline)
                }
                if !session.noticeInboxIssue.isEmpty { Text(session.noticeInboxIssue).font(.footnote) }
            }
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
            Section {
                Toggle("Requests and failures only", isOn: $preferences.attentionOnly)
                hour("Quiet from", selection: $preferences.quietStart)
                hour("Until", selection: $preferences.quietEnd)
            } footer: {
                Text("Hours use UTC. Set both hours equal to disable quiet hours. Silenced alerts remain in Activity.")
            }
            ForEach(session.targets) { target in
                let rows = target.id == session.targetID ? session.threads : (target.sessions ?? [])
                Section(target.label) {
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
