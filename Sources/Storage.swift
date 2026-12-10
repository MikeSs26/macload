import Foundation

enum Storage {
    private static let maxFileBytes = 5 * 1_048_576

    private struct HistoryRow: Codable {
        var time: String
        var level: Level
        var reasons: [String]
        var pressure: Int
        var freePct: Int
        var usedGB: Double
        var compressedGB: Double
        var swapGB: Double
        var swapoutMBs: Double
        var cpuPct: Double
        var load1: Double
        var thermal: String
        var diskWriteMBs: Double
        var agents: Int
        var working: Int
        var top: [String]
        var topCpu: [String]
        var topDiskWriters: [String]
    }

    static func readThresholds() -> Thresholds {
        guard let data = try? Data(contentsOf: Paths.thresholds),
              let t = try? JSONDecoder().decode(Thresholds.self, from: data) else { return Thresholds() }
        return t
    }

    static func readSnapshot() -> Snapshot? {
        guard let data = try? Data(contentsOf: Paths.snapshot) else { return nil }
        return try? JSONDecoder().decode(Snapshot.self, from: data)
    }

    static func writeSnapshot(_ s: Snapshot) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(s) else { return }
        try? data.write(to: Paths.snapshot, options: .atomic)
    }

    static func appendHistory(_ s: Snapshot) {
        let m = s.metrics
        let row = HistoryRow(time: s.time, level: s.level, reasons: s.reasons, pressure: m.pressure, freePct: m.freePct,
                             usedGB: m.usedGB, compressedGB: m.compressedGB, swapGB: m.swapUsedGB, swapoutMBs: m.swapoutMBs,
                             cpuPct: m.cpuPct, load1: m.load1, thermal: m.thermal, diskWriteMBs: m.diskWriteMBs, agents: s.agents.total,
                             working: s.agents.working,
                             top: s.groups.prefix(4).map { String(format: "%@ %@ cpu %.0f%%", $0.name, Format.memory($0.memoryMB), $0.cpuPct) },
                             topCpu: s.topCpu.map { String(format: "%@ %.0f%%", $0.name, $0.cpuPct) },
                             topDiskWriters: s.topDiskWriters.map { String(format: "%@ %.1f MB/s", $0.name, $0.diskWriteMBs) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(row) else { return }
        append(data, to: Paths.history)
    }

    static func appendEvent(_ s: Snapshot) {
        guard let data = try? JSONEncoder().encode(s) else { return }
        append(data, to: Paths.events)
    }

    private static func append(_ data: Data, to url: URL) {
        let fm = FileManager.default
        if let attributes = try? fm.attributesOfItem(atPath: url.path),
           let size = attributes[.size] as? Int, size > maxFileBytes {
            let rotated = url.appendingPathExtension("1")
            try? fm.removeItem(at: rotated)
            try? fm.moveItem(at: url, to: rotated)
        }
        if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data + Data([0x0A]))
    }
}
