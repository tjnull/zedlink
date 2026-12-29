import Foundation
import Combine
import WatchConnectivity

/// Anonymous summaries only. No request IDs, hostnames, prompts, or credentials.
struct WatchReport: Codable, Equatable {
    struct Agent: Codable, Equatable, Identifiable {
        let id: Int
        let phase: String
        let updated: Date
    }
    let sampled: Date
    let connected: Bool
    let running: Int
    let attention: Int
    let agents: [Agent]

    func isCurrent(at date: Date) -> Bool {
        connected && (0..<90).contains(date.timeIntervalSince(sampled))
    }

    static let unavailable = Self(sampled: .distantPast, connected: false, running: 0, attention: 0, agents: [])
}

@MainActor final class WatchRelay: NSObject, ObservableObject, WCSessionDelegate {
    static let shared = WatchRelay()
    @Published private(set) var report = WatchReport.unavailable
    @Published private(set) var status = "Connecting…"

    func activate() {
        guard WCSession.isSupported() else { status = "Watch unavailable"; return }
        let session = WCSession.default
        if session.delegate == nil { session.delegate = self }
        if session.activationState == .notActivated { session.activate() }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        let success = state == .activated && error == nil
        Task { @MainActor in
            guard success else { self.status = "Companion unavailable"; return }
            #if os(iOS)
            self.send()
            #else
            self.receive(session.receivedApplicationContext)
            #endif
        }
    }

    #if os(iOS)
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        Task { @MainActor in self.report = .unavailable; session.activate() }
    }
    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in self.send() }
    }

    func publish(_ value: WatchReport) {
        report = value
        activate()
        send()
    }

    private func send() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        guard session.isPaired && session.isWatchAppInstalled else {
            status = "Install ZedLink on your paired Watch"
            return
        }
        do {
            try session.updateApplicationContext(["summary": try JSONEncoder().encode(report)])
            status = report.connected ? "Summary queued for Watch" : "No live summary"
        } catch { status = "Couldn’t sync with Watch" }
    }
    #else
    nonisolated func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
        let data = context["summary"] as? Data
        Task { @MainActor in self.apply(data) }
    }

    private func receive(_ context: [String: Any]) { apply(context["summary"] as? Data) }

    private func apply(_ data: Data?) {
        report = data.flatMap { try? JSONDecoder().decode(WatchReport.self, from: $0) } ?? .unavailable
        status = report.connected ? "Last phone update" : "Open ZedLink on iPhone"
    }
    #endif
}
