import ActivityKit
import Foundation

struct AgentActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        let phase: String

        var title: String {
            switch phase {
            case "approval": return "Approval needed"
            case "input": return "Waiting for input"
            case "tool": return "Running a tool"
            case "compacting": return "Compacting context"
            case "finished": return "Turn finished"
            case "stopped": return "Turn stopped"
            case "failed": return "Turn failed"
            case "unavailable": return "Session unavailable"
            default: return "Agent working"
            }
        }

        var symbol: String {
            switch phase {
            case "approval", "input": return "hand.raised.fill"
            case "tool": return "wrench.and.screwdriver.fill"
            case "finished": return "checkmark.circle.fill"
            case "stopped": return "stop.circle"
            case "failed", "unavailable": return "exclamationmark.triangle.fill"
            default: return "waveform"
            }
        }
    }

    let started: Date
    var slot: Int? = nil
}
