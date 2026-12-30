import ActivityKit
import SwiftUI
import WidgetKit

@main struct ZedLinkWidgets: WidgetBundle {
    var body: some Widget {
        ZedLinkActivity()
        WorkspaceShortcutsWidget()
        AgentSummaryWidget()
    }
}

struct ZedLinkActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AgentActivityAttributes.self) { context in
            HStack(spacing: 12) {
                statusIcon(context).font(.title2).frame(width: 42, height: 42)
                    .background(.white.opacity(0.08), in: Circle())
                VStack(alignment: .leading, spacing: 4) {
                    Text("ZedLink · Agent \(context.attributes.slot ?? 1)").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    Text(title(context)).font(.headline)
                }
                Spacer()
                elapsed(context)
            }
            .padding()
            .foregroundStyle(.white)
            .activityBackgroundTint(Color(red: 0.045, green: 0.055, blue: 0.08))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { statusIcon(context) }
                DynamicIslandExpandedRegion(.center) { Text("Agent \(context.attributes.slot ?? 1)").font(.headline) }
                DynamicIslandExpandedRegion(.trailing) { elapsed(context) }
                DynamicIslandExpandedRegion(.bottom) { Text(title(context)).font(.subheadline) }
            } compactLeading: {
                statusIcon(context)
            } compactTrailing: {
                Text(context.isStale ? "?" : String(context.attributes.slot ?? 1)).font(.caption.bold())
            } minimal: {
                statusIcon(context)
            }
        }
    }

    private func title(_ context: ActivityViewContext<AgentActivityAttributes>) -> String {
        context.isStale ? "Open ZedLink to update" : context.state.title
    }

    private func statusIcon(_ context: ActivityViewContext<AgentActivityAttributes>) -> some View {
        Image(systemName: context.isStale ? "clock" : context.state.symbol)
            .foregroundStyle(context.isStale || ["input", "approval", "failed"].contains(context.state.phase) ? Color.orange : Color.cyan)
            .accessibilityLabel(title(context))
    }

    @ViewBuilder private func elapsed(_ context: ActivityViewContext<AgentActivityAttributes>) -> some View {
        if !context.isStale && ["working", "tool", "compacting"].contains(context.state.phase) {
            Text(context.attributes.started, style: .timer).font(.caption.monospacedDigit())
                .multilineTextAlignment(.trailing).frame(width: 68)
                .accessibilityLabel("Time following this turn")
        }
    }
}

private struct ShortcutEntry: TimelineEntry {
    let date = Date()
}

private struct ShortcutTimeline: TimelineProvider {
    func placeholder(in context: Context) -> ShortcutEntry { ShortcutEntry() }
    func getSnapshot(in context: Context, completion: @escaping (ShortcutEntry) -> Void) {
        completion(ShortcutEntry())
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<ShortcutEntry>) -> Void) {
        completion(Timeline(entries: [ShortcutEntry()], policy: .never))
    }
}

/// No shared credentials, project names, prompts or stale device status.
private struct WorkspaceShortcutsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "dev.zedlink.shortcuts", provider: ShortcutTimeline()) { _ in
            VStack(alignment: .leading, spacing: 10) {
                Label("ZedLink", systemImage: "link").font(.headline)
                HStack(spacing: 12) {
                    destination("Sessions", "bubble.left.and.bubble.right", "sessions")
                    destination("Activity", "bell", "activity")
                    destination("Machines", "desktopcomputer", "connections")
                }
            }
            .containerBackground(.background, for: .widget)
            .widgetURL(URL(string: "zedlink://sessions"))
        }
        .configurationDisplayName("ZedLink shortcuts")
        .description("Open sessions, activity or paired machines.")
        .supportedFamilies([.systemMedium])
    }

    private func destination(_ title: String, _ symbol: String, _ path: String) -> some View {
        Link(destination: URL(string: "zedlink://" + path)!) {
            VStack(spacing: 7) {
                Image(systemName: symbol).font(.title2).foregroundStyle(.blue)
                Text(title).font(.caption).lineLimit(1).minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity, minHeight: 64)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
        }
    }
}

private struct SummaryEntry: TimelineEntry {
    let date: Date
    let counts: AgentSummary?
}

private struct SummaryTimeline: TimelineProvider {
    func placeholder(in context: Context) -> SummaryEntry { SummaryEntry(date: .now, counts: nil) }
    func getSnapshot(in context: Context, completion: @escaping (SummaryEntry) -> Void) {
        completion(SummaryEntry(date: .now, counts: AgentSummary.read()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<SummaryEntry>) -> Void) {
        let now = Date()
        let value = AgentSummary.read(now: now)
        var entries = [SummaryEntry(date: now, counts: value)]
        if let value { entries.append(SummaryEntry(date: value.expiry, counts: nil)) }
        completion(Timeline(entries: entries, policy: .atEnd))
    }
}

private struct AgentSummaryWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: AgentSummary.kind, provider: SummaryTimeline()) { entry in
            VStack(alignment: .leading, spacing: 6) {
                Label("ZedLink", systemImage: "link").font(.headline)
                if let summary = entry.counts {
                    Text("\(summary.running) running").bold().foregroundStyle(.mint)
                    Text("\(summary.attention) to review").bold().foregroundStyle(.orange)
                    Text(summary.sampled, style: .time).font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("No recent status").font(.subheadline)
                }
            }.minimumScaleFactor(0.8).privacySensitive()
                .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Agent status")
        .description("Recent anonymous counts for the current workspace.")
        .supportedFamilies([.systemSmall])
    }
}
