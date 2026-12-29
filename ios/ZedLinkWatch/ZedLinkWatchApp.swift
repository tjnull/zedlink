import SwiftUI

@main @MainActor struct ZedLinkWatchApp: App {
    @StateObject private var relay = WatchRelay.shared
    var body: some Scene {
        WindowGroup {
            NavigationStack {
                TimelineView(.periodic(from: .now, by: 15)) { tick in
                    let report = relay.report
                    let fresh = report.isCurrent(at: tick.date)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 9) {
                            Label(fresh ? "Phone snapshot" : report.connected ? "Last known" : relay.status,
                                  systemImage: fresh ? "iphone" : "clock")
                                .foregroundStyle(fresh ? Color.mint : Color.orange).font(.caption2)
                            if report.connected {
                                Text(report.sampled, style: .relative).font(.caption2).foregroundStyle(.secondary)
                                HStack {
                                    count(report.running, "Running", .cyan)
                                    count(report.attention, "Review", .orange)
                                }
                                Text("Followed agents").font(.caption.bold())
                                if report.agents.isEmpty {
                                    Text("Follow a turn on iPhone to see it here.").foregroundStyle(.secondary).font(.caption2)
                                }
                                ForEach(report.agents) { agent in
                                    VStack(alignment: .leading) {
                                        Text("Agent \(agent.id)").font(.caption2).foregroundStyle(.secondary)
                                        Text(agent.phase).font(.caption.bold()).foregroundStyle(
                                            fresh && tick.date.timeIntervalSince(agent.updated) < 180 ? Color.white : .secondary)
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                }
                                if !fresh { Text("Open the phone app to refresh.").font(.caption2) }
                            } else {
                                Text("Turn on Watch summaries in iPhone Settings inside ZedLink.").font(.caption)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .navigationTitle("ZedLink")
            }.task { relay.activate() }
        }
    }

    private func count(_ value: Int, _ label: String, _ color: Color) -> some View {
        VStack {
            Text(String(value)).font(.title2.bold().monospacedDigit()).foregroundStyle(color)
            Text(label).font(.caption2).lineLimit(1).minimumScaleFactor(0.75)
        }.frame(maxWidth: .infinity).padding(.vertical, 6)
            .background(color.opacity(0.13), in: RoundedRectangle(cornerRadius: 10))
    }
}
