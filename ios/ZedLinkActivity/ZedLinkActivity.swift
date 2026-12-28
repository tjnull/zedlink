import ActivityKit
import SwiftUI
import WidgetKit

@main struct ZedLinkActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AgentActivityAttributes.self) { context in
            HStack(spacing: 12) {
                statusIcon(context).font(.title2).frame(width: 42, height: 42)
                    .background(.white.opacity(0.08), in: Circle())
                VStack(alignment: .leading, spacing: 4) {
                    Text("ZedLink").font(.caption.weight(.medium)).foregroundStyle(.secondary)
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
                DynamicIslandExpandedRegion(.center) { Text("ZedLink").font(.headline) }
                DynamicIslandExpandedRegion(.trailing) { elapsed(context) }
                DynamicIslandExpandedRegion(.bottom) { Text(title(context)).font(.subheadline) }
            } compactLeading: {
                statusIcon(context)
            } compactTrailing: {
                Text(context.isStale ? "?" : "Z").font(.caption.bold())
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
