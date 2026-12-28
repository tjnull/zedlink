import Foundation
import Combine

enum SessionActivity: String, CaseIterable {
    case approval = "Approval needed", input = "Input needed", failed = "Request failed"
    case retrying = "Retrying", compacting = "Compacting context", generating = "Working", ready = "Ready", unknown = "Unknown"
    init(_ thread: NativeThread) {
        if (thread.approvalCount ?? 0) > 0 || thread.activity.isWaitingForApproval { self = .approval }
        else if (thread.inputCount ?? 0) > 0 { self = .input }
        else if thread.retrying { self = .retrying }
        else if thread.activity.isCompacting { self = .compacting }
        else if thread.activity.isWorking || thread.status == "Generating" { self = .generating }
        else if thread.status == "Idle" && thread.failed { self = .failed }
        else if thread.status == "Idle" { self = .ready }
        else { self = .unknown }
    }
    var attention: Bool { [.approval, .input, .failed].contains(self) }
    var running: Bool { [.compacting, .generating, .retrying].contains(self) }
    var inProgress: Bool { running || self == .approval || self == .input }
    var priority: Int { self == .approval || self == .input ? 0 : running ? 1 : 2 }
    var group: String { attention ? "Needs attention" : running ? "Running" : "Ready & other" }
}

enum SessionFilter: String {
    case current = "Current", running = "Running", shared = "Shared"
    case attention = "Needs attention", pinned = "Pinned", updated = "Updated"
    case archived = "Archived", saved = "Saved copies", removed = "Removed"

    static let primary: [Self] = [.current, .running, .shared]

    func includes(_ thread: NativeThread, live: Bool, archived: Bool, pinned: Bool, updated: Bool, saved: Bool) -> Bool {
        let activity = SessionActivity(thread)
        switch self {
        case .archived: return archived
        case .removed: return false // The caller matches removed IDs against exposed sessions.
        case .saved: return !archived && !live && saved
        case _ where !live: return false
        case .running: return activity.running
        case .attention: return activity.attention
        case _ where archived: return false
        case .current: return activity.inProgress || thread.desktopSelected
        case .shared: return true
        case .pinned: return pinned
        case .updated: return updated
        }
    }
}

@MainActor final class SessionLibrary: ObservableObject {
    @Published private(set) var archived: Set<String>
    @Published private(set) var removed: Set<String>
    @Published private(set) var pins: Set<String>
    @Published private(set) var updated: Set<String> = []
    @Published private(set) var recent: [String]
    @Published private(set) var openedAt: [String: Date]
    private var signatures: [String: NativeThread] = [:]
    @Published private(set) var favoriteProjects: [String: [String]]
    @Published private(set) var recentProjects: [String: [String]]
    private let defaults: UserDefaults

    func toggleFavorite(_ id: String, gateway: String) {
        guard !gateway.isEmpty, !id.isEmpty else { return }
        var ids = favoriteProjects[gateway] ?? []
        if ids.contains(id) { ids.removeAll { $0 == id } } else { ids.append(id) }
        favoriteProjects[gateway] = ids
        defaults.set(favoriteProjects, forKey: "zedlink.favoriteProjects")
    }

    func visited(_ id: String, gateway: String) {
        guard !gateway.isEmpty, !id.isEmpty, recentProjects[gateway]?.first != id else { return }
        let others = (recentProjects[gateway] ?? []).filter { $0 != id }
        recentProjects[gateway] = [id] + Array(others.prefix(7))
        defaults.set(recentProjects, forKey: "zedlink.recentProjects")
    }

    func ranked(_ targets: [ZedTarget], gateway: String) -> [ZedTarget] {
        let favorites = favoriteProjects[gateway] ?? []
        let visits = recentProjects[gateway] ?? []
        func rank(_ target: ZedTarget) -> Int {
            let offline = target.available && !target.stale ? 0 : 100
            let favorite = favorites.contains(target.id) ? 0 : 20
            return offline + favorite + (visits.firstIndex(of: target.id) ?? 10)
        }
        return targets.sorted {
            let a = rank($0), b = rank($1)
            if a != b { return a < b }
            return $0.displayName(in: targets).localizedStandardCompare($1.displayName(in: targets)) == .orderedAscending
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        favoriteProjects = defaults.dictionary(forKey: "zedlink.favoriteProjects") as? [String: [String]] ?? [:]
        recentProjects = defaults.dictionary(forKey: "zedlink.recentProjects") as? [String: [String]] ?? [:]
        archived = Set(defaults.stringArray(forKey: "zedlink.sessionArchive") ?? [])
        removed = Set(defaults.stringArray(forKey: "zedlink.sessionRemoved") ?? [])
        pins = Set(defaults.stringArray(forKey: "zedlink.sessionPins") ?? [])
        openedAt = defaults.dictionary(forKey: "zedlink.sessionOpenedAt") as? [String: Date] ?? [:]
        recent = defaults.stringArray(forKey: "zedlink.sessionRecent") ?? []
    }
    nonisolated static func key(profile: String, target: String, thread: String) -> String {
        // Persist conversation identity, never connection epoch or transcript data.
        String(data: try! JSONEncoder().encode([profile, target, thread]), encoding: .utf8)!
    }
    func toggleArchive(_ key: String) {
        if archived.contains(key) { archived.remove(key) } else { archived.insert(key) }
        defaults.set(Array(archived).sorted(), forKey: "zedlink.sessionArchive")
    }
    func remove(_ key: String) {
        removed.insert(key)
        defaults.set(Array(removed).sorted(), forKey: "zedlink.sessionRemoved")
        if archived.contains(key) { toggleArchive(key) }
        if pins.contains(key) { toggle(key) }
        signatures.removeValue(forKey: key)
        updated.remove(key)
        recent.removeAll { $0 == key }
        openedAt.removeValue(forKey: key)
        defaults.set(recent, forKey: "zedlink.sessionRecent")
        defaults.set(openedAt, forKey: "zedlink.sessionOpenedAt")
    }
    func restore(_ key: String) {
        removed.remove(key)
        defaults.set(Array(removed).sorted(), forKey: "zedlink.sessionRemoved")
    }
    func toggle(_ key: String) {
        if pins.contains(key) { pins.remove(key) } else { pins.insert(key) }
        defaults.set(Array(pins).sorted(), forKey: "zedlink.sessionPins")
    }
    func observe(_ threads: [NativeThread], profile: String, target: String, selected: String?) {
        for thread in threads {
            let key = Self.key(profile: profile, target: target, thread: thread.id)
            guard !removed.contains(key) else { continue }
            if let previous = signatures[key], selected != thread.id,
               previous.lastSequence != thread.lastSequence || previous.status != thread.status || previous.currentTurnID != thread.currentTurnID || previous.activity != thread.activity || previous.retrying != thread.retrying || previous.failed != thread.failed ||
                (previous.approvalCount != nil && thread.approvalCount != nil && previous.approvalCount != thread.approvalCount) ||
                (previous.inputCount != nil && thread.inputCount != nil && previous.inputCount != thread.inputCount) { updated.insert(key) }
            signatures[key] = thread
            if selected == thread.id { updated.remove(key) }
        }
    }
    func seen(_ key: String) { updated.remove(key) }
    func opened(_ key: String, at date: Date = Date()) {
        guard !removed.contains(key) else { return }
        recent = [key] + Array(recent.filter { $0 != key }.prefix(99))
        let retained = Set(recent)
        openedAt = openedAt.filter { retained.contains($0.key) }
        openedAt[key] = date
        defaults.set(openedAt, forKey: "zedlink.sessionOpenedAt")
        defaults.set(recent, forKey: "zedlink.sessionRecent")
        seen(key)
    }
}
