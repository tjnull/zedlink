import SwiftUI
import Charts

struct MetricStrip: View {
    let values: [(String, Int?, Color)]
    @Environment(\.dynamicTypeSize) private var size
    var body: some View {
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) :
            AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        layout {
            ForEach(values, id: \.0) { title, count, tint in
                VStack(alignment: .leading, spacing: 5) {
                    Rectangle().fill(tint).frame(height: 2)
                    Text(count.map { String($0) } ?? "—").font(.title2.monospacedDigit().bold())
                        .foregroundStyle(ZLTheme.ink)
                    Text(title).font(.caption.weight(.medium)).foregroundStyle(ZLTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
            }
        }
    }
}

struct ActivityOverview: View {
    @EnvironmentObject private var session: SessionManager
    let running: Int
    let attention: Int

    private struct Day: Identifiable {
        let id: Date
        let completions: Int
        let other: Int
    }
    private var days: [Day] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let groups = Dictionary(grouping: session.noticeInbox) { calendar.startOfDay(for: $0.created) }
        return (-6...0).compactMap { delta in
            guard let date = calendar.date(byAdding: .day, value: delta, to: today) else { return nil }
            let events = groups[date] ?? []
            let count = events.filter { $0.kind == .completed }.count
            return Day(id: date, completions: count, other: events.count - count)
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(session.profile?.name ?? "Activity overview").font(.headline)
                Spacer()
                ConnectionStatusView(state: session.state)
            }
            MetricStrip(values: [
                ("Running", session.state == .live ? running : nil, ZLTheme.focus),
                ("Attention", session.state == .live ? attention : nil, ZLTheme.warning),
                ("Unread", session.unreadNotices.count, ZLTheme.healthy)
            ])
            let window = days
            if window.contains(where: { $0.completions + $0.other > 0 }) {
                Hairline()
                Text("Recent alerts · 7 days").font(.subheadline.weight(.semibold))
                Chart(window) { day in
                    BarMark(x: .value("Day", day.id, unit: .day), y: .value("Completed", day.completions))
                        .foregroundStyle(ZLTheme.healthy)
                    BarMark(x: .value("Day", day.id, unit: .day), y: .value("Other alerts", day.other))
                        .foregroundStyle(ZLTheme.focus)
                }
                .chartXAxis { AxisMarks(values: window.map(\.id)) { _ in AxisValueLabel(format: .dateTime.weekday(.abbreviated)) } }
                .chartYAxis(.hidden).frame(height: 92)
                HStack {
                    Label("\(window.reduce(0) { $0 + $1.completions }) completed", systemImage: "checkmark")
                        .foregroundStyle(ZLTheme.healthy)
                    Label("\(window.reduce(0) { $0 + $1.other }) other", systemImage: "bell")
                        .foregroundStyle(ZLTheme.focus)
                }.font(.caption.weight(.medium))
                Text("Based on alerts still in this inbox.").font(.caption).foregroundStyle(ZLTheme.muted)
            }
        }.padding(.vertical, 8)
    }
}

struct SessionOverview: View {
    @EnvironmentObject private var session: SessionManager
    let snapshot: ThreadSnapshot
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(snapshot.title).font(.headline)
            Label(session.state == .live ? session.liveActivity.displayText : "Last known activity",
                  systemImage: snapshot.isBusy ? "waveform" : "clock")
                .foregroundStyle(ZLTheme.focus).font(.subheadline)
            MetricStrip(values: [("Entries", snapshot.totalEntries, ZLTheme.focus),
                                 ("Queued", session.queuedMessages.count, ZLTheme.healthy),
                                 ("Approvals", snapshot.pendingApprovals.count, ZLTheme.warning)])
            if let settings = session.threadSettings {
                Text([settings.modelName, settings.effortName].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline.weight(.medium))
                if let used = settings.usedTokens, let max = settings.maxTokens, max > 0, used >= 0 {
                    ProgressView(value: min(1, Double(used) / Double(max))) {
                        Text("Context · \(used) of \(max) tokens").font(.caption)
                    }.tint(ZLTheme.focus)
                }
            }
            if let error = snapshot.agentError {
                Label(error.title, systemImage: "exclamationmark.triangle").foregroundStyle(ZLTheme.danger)
            }
            ForEach(snapshot.subagents) { child in
                Hairline()
                Label(child.title, systemImage: "arrow.triangle.branch").font(.subheadline)
                Text(child.status).font(.caption).foregroundStyle(ZLTheme.muted)
            }
            if let checked = session.lastSnapshotAt {
                HStack { Text("Last snapshot"); Text(checked, style: .relative); Text("ago") }
                    .font(.caption).foregroundStyle(ZLTheme.muted)
            }
        }.padding(14).background(ZLTheme.surface, in: RoundedRectangle(cornerRadius: 12))
    }
}

struct DebugOverview: View {
    @EnvironmentObject private var session: SessionManager
    var body: some View {
        let sessions = session.debuggerSessions.filter { !$0.terminated }
        let threads = sessions.flatMap(\.threads)
        let visible = session.capabilities.contains("debugger.snapshot")
        let paused = threads.filter { $0.status == "stopped" }.count
        VStack(alignment: .leading, spacing: 12) {
            Label("Debugger", systemImage: "ladybug").font(.title3.bold())
            Text(session.desktopDescription ?? session.profile?.name ?? "Desktop unavailable")
                .font(.subheadline).foregroundStyle(ZLTheme.muted)
            MetricStrip(values: [("Sessions", visible ? sessions.count : nil, ZLTheme.focus),
                                 ("Threads", visible ? threads.count : nil, ZLTheme.healthy),
                                 ("Paused", visible ? paused : nil, ZLTheme.warning)])
            if !threads.isEmpty {
                ProgressView(value: Double(paused), total: Double(threads.count)).tint(ZLTheme.warning)
                    .accessibilityLabel("Paused threads")
            }
            Label(session.state != .live ? "Disconnected · Last known state" :
                    !visible ? "Session viewing is off" : session.capabilities.contains("debugger.control") && !session.readOnly
                    ? "Thread controls available" : "View only",
                  systemImage: session.state == .live ? "desktopcomputer" : "wifi.slash")
                .font(.caption.weight(.medium)).foregroundStyle(ZLTheme.muted)
            if let updated = session.debuggerUpdatedAt {
                HStack { Text("Checked"); Text(updated, style: .time) }.font(.caption.monospacedDigit())
            }
        }.padding(.vertical, 6)
    }
}
