import Foundation

enum Level: String, Codable, Comparable {
    case green, yellow, red

    var rank: Int {
        switch self {
        case .green: return 0
        case .yellow: return 1
        case .red: return 2
        }
    }

    var label: String {
        switch self {
        case .green: return "verde"
        case .yellow: return "amarillo"
        case .red: return "rojo"
        }
    }

    init?(spanishOrEnglish value: String) {
        switch value.lowercased() {
        case "green", "verde": self = .green
        case "yellow", "amarillo": self = .yellow
        case "red", "rojo": self = .red
        default: return nil
        }
    }

    static func < (a: Level, b: Level) -> Bool { a.rank < b.rank }
}

struct Thresholds: Codable, Equatable {
    var freeYellowPct = 25
    var freeRedPct = 10
    var swapoutYellowMBs = 2.0
    var swapoutRedMBs = 20.0
    var swapYellowGB = 4.0
    var cpuYellowPct = 90.0
    var cpuRedPct = 98.0
    var suggestedAgents = 6
    var secondsToCalmDown = 30.0
    var minutesBetweenAlerts = 10.0

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Thresholds()
        freeYellowPct = try c.decodeIfPresent(Int.self, forKey: .freeYellowPct) ?? d.freeYellowPct
        freeRedPct = try c.decodeIfPresent(Int.self, forKey: .freeRedPct) ?? d.freeRedPct
        swapoutYellowMBs = try c.decodeIfPresent(Double.self, forKey: .swapoutYellowMBs) ?? d.swapoutYellowMBs
        swapoutRedMBs = try c.decodeIfPresent(Double.self, forKey: .swapoutRedMBs) ?? d.swapoutRedMBs
        swapYellowGB = try c.decodeIfPresent(Double.self, forKey: .swapYellowGB) ?? d.swapYellowGB
        cpuYellowPct = try c.decodeIfPresent(Double.self, forKey: .cpuYellowPct) ?? d.cpuYellowPct
        cpuRedPct = try c.decodeIfPresent(Double.self, forKey: .cpuRedPct) ?? d.cpuRedPct
        suggestedAgents = try c.decodeIfPresent(Int.self, forKey: .suggestedAgents) ?? d.suggestedAgents
        secondsToCalmDown = try c.decodeIfPresent(Double.self, forKey: .secondsToCalmDown) ?? d.secondsToCalmDown
        minutesBetweenAlerts = try c.decodeIfPresent(Double.self, forKey: .minutesBetweenAlerts) ?? d.minutesBetweenAlerts
    }
}

struct Metrics: Codable, Equatable {
    var pressure: Int
    var freePct: Int
    var usedGB: Double
    var totalGB: Double
    var compressedGB: Double
    var swapUsedGB: Double
    var swapoutMBs: Double
    var cpuPct: Double
    var load1: Double
    var thermal: String
    var diskWriteMBs: Double
}

struct ProcessSummary: Codable {
    var pid: Int32
    var name: String
    var memoryMB: Int
    var cpuPct: Double
    var diskWriteMBs = 0.0
}

struct Agent: Codable {
    var pid: Int32
    var kind: String
    var memoryMB: Int
    var cpuPct: Double
    var active: Bool
}

struct Group: Codable {
    var name: String
    var kind: String
    var memoryMB: Int
    var cpuPct: Double
    var processCount: Int
    var agents: [Agent]
    var top: [ProcessSummary]
}

struct AgentSummary: Codable {
    var total: Int
    var working: Int
    var idle: Int
    var memoryMB: Int
    var idleMemoryMB: Int
    var averageMB: Int
}

struct Snapshot: Codable {
    var version = 1
    var time: String
    var epoch: Double
    var level: Level
    var forced: Bool
    var reasons: [String]
    var metrics: Metrics
    var agents: AgentSummary
    var groups: [Group]
    var topCpu: [ProcessSummary]
    var topDiskWriters: [ProcessSummary]
    var thresholds: Thresholds
}

struct ForcedLevel: Codable {
    var level: Level
    var until: Double
}

enum Paths {
    static let directory: URL = {
        let base = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/macload", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }()
    static let snapshot = directory.appendingPathComponent("state.json")
    static let history = directory.appendingPathComponent("history.jsonl")
    static let events = directory.appendingPathComponent("events.jsonl")
    static let thresholds = directory.appendingPathComponent("thresholds.json")
    static let forced = directory.appendingPathComponent("forced.json")
}

enum Format {
    static let panama = TimeZone(identifier: "America/Panama")!

    static func memory(_ mb: Int) -> String {
        mb >= 1024 ? String(format: "%.1f GB", Double(mb) / 1024) : "\(mb) MB"
    }

    static func isoTime(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = panama
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: date)
    }

    static func shortTime(_ date: Date) -> String {
        let f = DateFormatter()
        f.timeZone = panama
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "h:mm:ss a"
        return f.string(from: date)
    }

    static func pressure(_ level: Int) -> String {
        level >= 4 ? "crítica" : level >= 2 ? "en advertencia" : "normal"
    }

    static func usage(_ m: Metrics) -> String {
        String(format: "%.1f de %.0f GB en uso", m.usedGB, m.totalGB)
    }

    static func thermal(_ state: String) -> String {
        switch state {
        case "fair": return "algo alta"
        case "serious": return "alta"
        case "critical": return "crítica"
        default: return "normal"
        }
    }

    static func plural(_ n: Int, _ singular: String, _ pluralForm: String) -> String {
        "\(n) \(n == 1 ? singular : pluralForm)"
    }
}
