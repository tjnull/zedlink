import SwiftUI
import Charts

struct BenchmarkSample: Codable, Identifiable, Equatable {
    let id: UUID
    let date: Date
    let kind: String
    let setup: String
    let seconds: Double
    let firstReply: Double?
    let tools: Int
    let agents: Int
    let passed: Bool
    let outcome: String?
    let startingContextTokens: Int?
    let hardware: BenchmarkHardware?

    init?(_ run: BenchmarkRun, date: Date = Date()) {
        guard let duration = run.duration, duration.isFinite, duration >= 0 else { return nil }
        id = run.id
        self.date = run.completedAt ?? date
        kind = run.plan.kind.rawValue
        setup = String(run.plan.setup.prefix(300))
        seconds = duration
        firstReply = run.firstReply
        tools = run.tools
        agents = run.children
        passed = run.passed
        outcome = run.outcome
        startingContextTokens = run.plan.configuration?.usedTokens
        hardware = run.hardware.samples > 0 ? run.hardware : nil
    }

    static func percentile(_ samples: [Double], _ percent: Int) -> Double? {
        let values = samples.filter { $0.isFinite && $0 >= 0 }.sorted()
        guard !values.isEmpty, (1...100).contains(percent) else { return nil }
        return values[(values.count * percent - 1) / 100]
    }

    static func export(_ samples: [Self]) -> String? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? encoder.encode(samples)).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func csv(_ samples: [Self]) -> String {
        let dates = ISO8601DateFormatter()
        var rows = ["date,kind,setup,seconds,first_reply_seconds,tools,agents,passed,starting_context_tokens,hardware_samples,logical_cpus,cpu_mean_percent,cpu_peak_percent,ram_peak_mib,swap_peak_mib,gpu_peak_percent,vram_peak_mib"]
        for sample in samples {
            let label = sample.setup.replacingOccurrences(of: "\"", with: "\"\"")
            // Model and harness names come from the desktop. Keep them literal in spreadsheets.
            let first = label.trimmingCharacters(in: .whitespacesAndNewlines).first
            let escaped = first.map { "=+-@".contains($0) } == true ? "'" + label : label
            let fields = [dates.string(from: sample.date), sample.kind, "\"" + escaped + "\"",
                          String(sample.seconds), sample.firstReply.map { String($0) } ?? "",
                          String(sample.tools), String(sample.agents), String(sample.passed),
                          sample.startingContextTokens.map { String($0) } ?? ""]
            rows.append((fields + (sample.hardware?.csv ?? Array(repeating: "", count: 8))).joined(separator: ","))
        }
        return rows.joined(separator: "\r\n")
    }
}

struct BenchmarkArchive {
    let name: String
    var defaults = UserDefaults.standard
    var vault = LocalVault.shared
    var enabled: Bool { defaults.bool(forKey: name + ".enabled") }

    func read() throws -> [BenchmarkSample] {
        guard let data = defaults.data(forKey: name) else { return [] }
        return try JSONDecoder().decode([BenchmarkSample].self, from: vault.open(data, scope: name))
    }

    func remember(_ item: BenchmarkSample) throws {
        guard enabled else { return }
        let previous = try read()
        let next = [item] + Array(previous.filter { $0.id != item.id }.prefix(199))
        defaults.set(try vault.seal(JSONEncoder().encode(next), scope: name), forKey: name)
    }

    func setEnabled(_ value: Bool) {
        defaults.set(value, forKey: name + ".enabled")
        if !value { defaults.removeObject(forKey: name) }
    }
}

struct BenchmarkHistory: View {
    let archive: BenchmarkArchive
    let kind: BenchmarkKind
    let recent: [BenchmarkSample]
    @State private var saved: [BenchmarkSample] = []
    @State private var enabled = false
    @State private var unavailable = false
    @State private var confirmClear = false
    @State private var setup = ""

    private var samples: [BenchmarkSample] {
        var seen = Set<UUID>()
        return (recent + saved).filter {
            $0.kind == kind.rawValue && seen.insert($0.id).inserted
        }
    }

    var body: some View {
        let rows = samples
        let choices = Set(rows.map(\.setup)).sorted()
        let filtered = rows.filter { setup.isEmpty || setup == $0.setup }
        Section {
            Toggle("Keep results on this iPhone or iPad", isOn: Binding(get: { enabled }, set: {
                if $0 { archive.setEnabled(true); reload() } else { confirmClear = true }
            }))
            if unavailable { Text("Unlock this device to read saved results.").foregroundStyle(ZLTheme.warning) }
            if choices.count > 1 {
                Picker("Setup", selection: $setup) {
                    Text("All setups").tag("")
                    ForEach(choices, id: \.self) { Text($0).tag($0) }
                }
            }
            if !filtered.isEmpty {
                summary(filtered)
                HStack {
                    if let json = BenchmarkSample.export(filtered) {
                        ShareLink(item: json) { Label("JSON", systemImage: "square.and.arrow.up") }
                    }
                    Spacer()
                    ShareLink(item: BenchmarkSample.csv(filtered)) { Label("CSV", systemImage: "tablecells") }
                }.buttonStyle(.borderless)
            }
        } header: { Text("Workspace history") }
        footer: {
            Text("Save up to 200 future measurements for this workspace. Exports include setup names, timings and available hardware summaries. Prompt text, answers and conversation names are excluded.")
        }
        .onAppear { reload() }
        .onChange(of: recent.first?.id) { _, _ in reload() }
        .onChange(of: kind) { _, _ in setup = "" }
        .confirmationDialog("Stop saving and delete this workspace’s benchmark history?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Delete history", role: .destructive) { archive.setEnabled(false); reload() }
        }
    }

    private func summary(_ rows: [BenchmarkSample]) -> some View {
        let times = rows.map(\.seconds)
        let passes = rows.filter(\.passed).count
        return VStack(alignment: .leading, spacing: 8) {
            Text("\(passes) of \(rows.count) passed").font(.headline)
            Text("P50 \(seconds(times, 50))  ·  P95 \(seconds(times, 95))")
                .font(.caption.monospacedDigit())
            if rows.count > 1 {
                Chart(Array(rows.prefix(30).reversed())) { sample in
                    BarMark(x: .value("Run", sample.date), y: .value("Seconds", sample.seconds))
                        .foregroundStyle(sample.passed ? ZLTheme.healthy : ZLTheme.warning)
                        .accessibilityLabel(Text(sample.setup + (sample.passed ? " passed" : " failed")))
                        .accessibilityValue(Text(String(format: "%.2f seconds", sample.seconds)))
                }.frame(height: 115)
                Text("Latest 30 runs · elapsed seconds").font(.caption).foregroundStyle(ZLTheme.muted)
            }
            if let last = rows.first, let prior = rows.dropFirst().first(where: { $0.setup == last.setup && $0.passed }),
               last.passed, prior.seconds > 0 {
                Text(String(format: "%+.1f%% elapsed time vs previous pass on the same setup", (last.seconds / prior.seconds - 1) * 100))
                    .font(.caption.monospacedDigit())
            }
        }.padding(.vertical, 4)
    }

    private func seconds(_ times: [Double], _ percent: Int) -> String {
        BenchmarkSample.percentile(times, percent).map { String(format: "%.2f s", $0) } ?? "—"
    }

    private func reload() {
        enabled = archive.enabled
        do { saved = try archive.read(); unavailable = false }
        catch { saved = []; unavailable = true }
        if !samples.contains(where: { $0.setup == setup }) { setup = "" }
    }
}
