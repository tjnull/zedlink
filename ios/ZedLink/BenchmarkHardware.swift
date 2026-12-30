import SwiftUI

struct ProviderLimit: Decodable, Equatable {
    let provider: String
    let unit: String
    let limit: Int
    let remaining: Int
    let observed: Int
    let reset: Int

    func matches(_ name: String?, at now: Int) -> Bool {
        provider == name && ["tokens", "requests"].contains(unit) && limit > 0 && limit <= 1_000_000_000_000 &&
            remaining >= 0 && remaining <= limit && observed >= now - 300 && observed <= now && reset > now
    }
}

struct HardwareSample: Decodable, Equatable {
    let providerLimits: [ProviderLimit]?
    struct GPU: Decodable, Equatable {
        let index: Int
        let busyPercent: Int?
        let vramUsedMib: Int?
        let vramTotalMib: Int?
    }
    let timestamp: Int
    let logicalCpus: Int
    let cpuPercent: Double?
    let memoryUsedMib: Int
    let memoryTotalMib: Int
    let swapUsedMib: Int
    let swapTotalMib: Int
    let gpus: [GPU]?

    static func parse(_ response: [String: Any]) -> Self? {
        guard response["enabled"] as? Bool == true, let sample = response["sample"] as? [String: Any],
              let data = try? JSONSerialization.data(withJSONObject: sample) else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let value = try? decoder.decode(Self.self, from: data),
              value.timestamp > 0, value.logicalCpus >= 0, value.memoryTotalMib > 0,
              value.memoryUsedMib >= 0, value.memoryUsedMib <= value.memoryTotalMib,
              value.swapUsedMib >= 0, value.swapUsedMib <= value.swapTotalMib,
              value.cpuPercent.map({ (0...100).contains($0) }) ?? true,
              (value.gpus ?? []).count <= 8,
              (value.gpus ?? []).allSatisfy({ gpu in
                  (0..<8).contains(gpu.index) && (0...100).contains(gpu.busyPercent ?? 0)
                      && (gpu.vramUsedMib ?? 0) >= 0 && (gpu.vramUsedMib ?? 0) <= (gpu.vramTotalMib ?? 0)
              }) else { return nil }
        return value
    }
}

/// Fixed-size aggregate. A model can run on a different machine from its gateway.
struct BenchmarkHardware: Codable, Equatable {
    private(set) var samples = 0
    private(set) var lastTimestamp = 0
    private(set) var logicalCPUs = 0
    private(set) var cpuReadings = 0
    private(set) var meanCPU: Double?
    private(set) var peakCPU: Double?
    private(set) var peakRAMMiB = 0
    private(set) var peakSwapMiB = 0
    private(set) var peakGPU: Int?
    private(set) var peakVRAMMiB: Int?

    mutating func ingest(_ sample: HardwareSample) {
        guard sample.timestamp > lastTimestamp else { return }
        samples += 1
        lastTimestamp = sample.timestamp
        logicalCPUs = sample.logicalCpus
        peakRAMMiB = max(peakRAMMiB, sample.memoryUsedMib)
        peakSwapMiB = max(peakSwapMiB, sample.swapUsedMib)
        if let cpu = sample.cpuPercent {
            let mean = meanCPU ?? 0
            cpuReadings += 1
            meanCPU = mean + (cpu - mean) / Double(cpuReadings)
            peakCPU = max(peakCPU ?? 0, cpu)
        }
        for gpu in sample.gpus ?? [] {
            if let busy = gpu.busyPercent { peakGPU = max(peakGPU ?? 0, busy) }
            if let used = gpu.vramUsedMib { peakVRAMMiB = max(peakVRAMMiB ?? 0, used) }
        }
    }

    var csv: [String] {
        [String(samples), String(logicalCPUs), meanCPU.map { String($0) } ?? "",
         peakCPU.map { String($0) } ?? "", String(peakRAMMiB), String(peakSwapMiB),
         peakGPU.map { String($0) } ?? "", peakVRAMMiB.map { String($0) } ?? ""]
    }
    var summary: String {
        var fields = ["\(samples) samples", "RAM peak \(peakRAMMiB) MiB"]
        if let cpu = meanCPU { fields.append(String(format: "CPU avg %.1f%%", cpu)) }
        if let gpu = peakGPU { fields.append("GPU peak \(gpu)%") }
        if let vram = peakVRAMMiB { fields.append("VRAM peak \(vram) MiB") }
        return fields.joined(separator: " · ")
    }
}

struct BenchmarkHardwarePanel: View {
    @EnvironmentObject private var session: SessionManager
    var body: some View {
        Section {
            if let sample = session.hardwareSample {
                if let cpu = sample.cpuPercent {
                    meter("CPU · \(sample.logicalCpus) logical", cpu, 100, String(format: "%.1f%%", cpu))
                } else { Text("Waiting for CPU interval…").font(.caption) }
                memory("RAM", sample.memoryUsedMib, sample.memoryTotalMib)
                if sample.swapTotalMib > 0 { memory("Swap", sample.swapUsedMib, sample.swapTotalMib) }
                ForEach(sample.gpus ?? [], id: \.index) { gpu in
                    if let busy = gpu.busyPercent { meter("GPU \(gpu.index)", Double(busy), 100, "\(busy)%") }
                    if let used = gpu.vramUsedMib, let total = gpu.vramTotalMib, total > 0 {
                        memory("GPU \(gpu.index) VRAM", used, total)
                    }
                }
                if sample.gpus?.isEmpty != false {
                    Text("GPU counters unavailable").font(.caption).foregroundStyle(.secondary)
                }
                if let run = session.benchmarkRun, run.hardware.samples > 0 {
                    Text(run.hardware.summary).font(.caption.monospacedDigit())
                }
            } else {
                Text(session.hardwareStatus).font(.footnote).foregroundStyle(.secondary)
            }
        } header: { Text("Gateway hardware") }
        footer: { Text("System-wide readings on the gateway machine. The model may run elsewhere. Short runs may finish between samples.") }
    }

    private func memory(_ name: String, _ used: Int, _ total: Int) -> some View {
        meter(name, Double(used), Double(total), "\(used) / \(total) MiB")
    }
    private func meter(_ name: String, _ used: Double, _ total: Double, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            LabeledContent(name, value: value).font(.caption.monospacedDigit())
            ProgressView(value: used, total: total).tint(used / total > 0.9 ? ZLTheme.warning : ZLTheme.focus)
        }.accessibilityElement(children: .combine)
    }
}
