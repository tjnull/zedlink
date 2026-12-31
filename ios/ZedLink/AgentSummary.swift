import Foundation

// Shared with the widget. Never write conversations, titles, tokens or routes here.
struct AgentSummary: Codable, Equatable {
    static let kind = "dev.zedlink.agent-summary"
    static let suite = "group.dev.zedlink.app"
    static let lifetime: TimeInterval = 90
    let sampled: Date
    let running: Int
    let attention: Int
    var expiry: Date { sampled.addingTimeInterval(Self.lifetime) }
    func current(at date: Date) -> Bool {
        sampled <= date && date < expiry && running >= 0 && attention >= 0
    }
    static func read(now: Date = Date()) -> Self? {
        guard let data = UserDefaults(suiteName: suite)?.data(forKey: kind),
              let value = try? JSONDecoder().decode(Self.self, from: data), value.current(at: now) else { return nil }
        return value
    }
}
