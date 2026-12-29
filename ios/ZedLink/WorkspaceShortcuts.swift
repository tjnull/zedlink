import AppIntents
import SwiftUI

enum WorkspaceDestination: Int {
    case sessions = 0, connections = 1, activity = 3

    static let activityType = "dev.zedlink.app.open-workspace"

    var route: String {
        switch self {
        case .sessions: return "zedlink://sessions"
        case .activity: return "zedlink://activity"
        case .connections: return "zedlink://connections"
        }
    }

    var title: String {
        switch self {
        case .sessions: return "ZedLink sessions"
        case .activity: return "ZedLink activity"
        case .connections: return "ZedLink connections"
        }
    }

    init?(route: URL) {
        switch route.absoluteString {
        case "zedlink://sessions": self = .sessions
        case "zedlink://activity": self = .activity
        case "zedlink://connections": self = .connections
        default: return nil
        }
    }
}

@MainActor final class WorkspaceLaunch: ObservableObject {
    static let shared = WorkspaceLaunch()
    @Published var destination: WorkspaceDestination?
}

struct ReviewZedActivity: AppIntent {
    static var title: LocalizedStringResource = "Review ZedLink activity"
    static var openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult {
        WorkspaceLaunch.shared.destination = .activity
        return .result()
    }
}

struct OpenZedSessions: AppIntent {
    static var title: LocalizedStringResource = "Open ZedLink sessions"
    static var openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult {
        WorkspaceLaunch.shared.destination = .sessions
        return .result()
    }
}

struct WorkspaceShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ReviewZedActivity(), phrases: ["Review activity in \(.applicationName)"],
                    shortTitle: "Review activity", systemImageName: "bell")
        AppShortcut(intent: OpenZedSessions(), phrases: ["Open sessions in \(.applicationName)"],
                    shortTitle: "Open sessions", systemImageName: "bubble.left.and.bubble.right")
    }
}
