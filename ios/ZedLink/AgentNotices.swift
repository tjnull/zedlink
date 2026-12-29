import Foundation

struct AgentNotice: Identifiable, Equatable {
    enum Kind: String {
        case approval, input, completed, cancelled, refused, failed, stopped
        case requestLimit = "request_limit"
        case outputLimit = "output_limit"

        var title: String {
            switch self {
            case .approval: "Approval needed"
            case .input: "Input needed"
            case .completed: "Turn completed"
            case .cancelled: "Turn cancelled"
            case .requestLimit: "Turn request limit reached"
            case .outputLimit: "Output limit reached"
            case .refused: "Request refused"
            case .failed: "Agent request failed"
            case .stopped: "Turn stopped"
            }
        }

        var symbol: String {
            switch self {
            case .approval: "hand.raised"
            case .input: "questionmark.bubble"
            case .completed: "checkmark.circle"
            case .cancelled: "stop.circle"
            default: "exclamationmark.circle"
            }
        }
    }

    let id: String
    let kind: Kind
    let target: String
    let instance: String
    let epoch: String
    let thread: String
    let created: Date

    init?(_ fields: [String: Any]) {
        guard let id = fields["id"] as? String, id.utf8.count == 64,
              id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              let rawKind = fields["kind"] as? String, let kind = Kind(rawValue: rawKind),
              let target = Self.field(fields, "target"), let instance = Self.field(fields, "instance"),
              let epoch = Self.field(fields, "epoch"), let thread = Self.field(fields, "thread"),
              let timestamp = fields["created"] as? Double, timestamp.isFinite, timestamp > 0 else { return nil }
        self.id = id
        self.kind = kind
        self.target = target
        self.instance = instance
        self.epoch = epoch
        self.thread = thread
        created = Date(timeIntervalSince1970: timestamp)
    }

    private static func field(_ fields: [String: Any], _ name: String) -> String? {
        guard let value = fields[name] as? String, !value.isEmpty, value.utf8.count <= 512 else { return nil }
        return value
    }

    func routingData(gateway: String) -> [String: String] {
        ["type": "push", "event": id, "kind": kind.rawValue, "gateway": gateway, "target": target,
         "instance": instance, "epoch": epoch, "thread": thread, "created": String(created.timeIntervalSince1970)]
    }
}

struct AlertPreferences: Codable, Equatable {
    var muted: [[String]] = []
    var attentionOnly = false
    var quietStart = 0
    var quietEnd = 0
    var snooze: [Int]?

    mutating func pause(for minutes: Int, now: Date = Date()) {
        guard (1...1440).contains(minutes) else { return }
        let start = Int(now.timeIntervalSince1970)
        snooze = [start, start + minutes * 60]
    }

    func pausedUntil(at now: Date) -> Date? {
        guard let snooze, snooze.count == 2, snooze[0] <= Int(now.timeIntervalSince1970),
              Int(now.timeIntervalSince1970) < snooze[1] else { return nil }
        return Date(timeIntervalSince1970: Double(snooze[1]))
    }

    enum CodingKeys: String, CodingKey {
        case muted
        case attentionOnly = "attention_only"
        case quietStart = "quiet_start"
        case quietEnd = "quiet_end"
        case snooze
    }

    mutating func toggle(_ key: [String]) {
        if muted.contains(key) { muted.removeAll { $0 == key } }
        else { muted.append(key) }
    }
}
