import SwiftUI
import UserNotifications

enum SessionAction: String, CaseIterable, Identifiable {
    case search = "Find in conversation", files = "Browse project files", changes = "Review Git changes"
    case terminal = "Open terminal", activity = "Review activity", commands = "Slash commands"
    case prompts = "Saved prompts", agent = "Agent settings", reminder = "Remind me to return"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .search: "magnifyingglass"
        case .files: "folder"
        case .changes: "arrow.triangle.branch"
        case .terminal: "terminal"
        case .activity: "clock"
        case .commands: "command"
        case .prompts: "bookmark"
        case .agent: "slider.horizontal.3"
        case .reminder: "bell.badge"
        }
    }
}

struct SessionActions: View {
    @EnvironmentObject private var session: SessionManager
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var date = Date().addingTimeInterval(3600)
    @State private var feedback = ""
    let threadID: String
    let choose: (SessionAction) -> Void

    private var actions: [SessionAction] {
        SessionAction.allCases.filter { action in
            guard search.isEmpty || action.rawValue.localizedCaseInsensitiveContains(search) else { return false }
            if action == .search { return true }
            guard session.state == .live, session.selectedThreadID == threadID else { return false }
            switch action {
            case .terminal: return session.capabilities.contains("terminal.list")
            case .files: return session.capabilities.contains("project.files")
            case .changes: return session.capabilities.contains("changes.snapshot")
            case .reminder: return !session.demoPreview
            default: return true
            }
        }
    }

    var body: some View {
        NavigationStack {
            List(actions) { action in
                if action == .reminder {
                    DisclosureGroup {
                        DatePicker("When", selection: $date, in: Date()...)
                        Text("Only a reminder is scheduled. No message is sent or included in the alert.")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button("Schedule reminder") { schedule() }
                        if !feedback.isEmpty { Text(feedback).font(.footnote) }
                    } label: { Label(action.rawValue, systemImage: action.icon) }
                } else {
                    Button { choose(action); dismiss() } label: {
                        Label(action.rawValue, systemImage: action.icon)
                    }
                }
            }
            .searchable(text: $search, prompt: "Search session actions")
            .navigationTitle("Session actions").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Close") { dismiss() } }
        }
    }

    private func schedule() {
        guard session.state == .live, session.selectedThreadID == threadID,
              let gateway = session.profile?.gatewayID, let target = session.targetID,
              let instance = session.instanceID, let epoch = session.epoch else {
            feedback = "Reconnect and reselect the session."
            return
        }
        let interval = date.timeIntervalSinceNow
        guard interval >= 60 else { feedback = "Choose a time at least one minute away."; return }
        let alerts = ApprovalNotifications.shared
        guard alerts.enabled && alerts.permitted else {
            feedback = "Enable alerts in Settings → Notifications first."
            return
        }
        let content = UNMutableNotificationContent()
        content.title = "ZedLink reminder"
        content.body = "Return to your session when you're ready."
        content.sound = .default
        content.userInfo = ["type":"reminder", "gateway":gateway, "target":target,
                            "thread":threadID, "instance":instance, "epoch":epoch]
        let id = "zedlink-reminder-" + UUID().uuidString
        let request = UNNotificationRequest(identifier: id, content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false))
        Task {
            let center = UNUserNotificationCenter.current()
            do {
                try await center.add(request)
                if !alerts.enabled {
                    center.removePendingNotificationRequests(withIdentifiers: [id])
                    feedback = "Alerts are off."
                } else { feedback = "Reminder scheduled." }
            } catch { feedback = "Could not schedule the reminder." }
        }
    }
}
