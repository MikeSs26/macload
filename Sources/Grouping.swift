import Foundation

struct ProcessInfoRow {
    var pid: Int32
    var ppid: Int32
    var name: String
    var path: String
    var cwd: String
    var memoryMB: Int
    var cpuPct: Double
    var cpuPctSlow: Double
    var diskWriteMBs: Double
    var isSystem: Bool
}

let agentExecutables: Set<String> = ["claude", "claude.exe", "codex", "gemini", "opencode", "amp"]
let activeAgentCpuPct = 2.0

func executableName(_ p: ProcessInfoRow) -> String {
    let base = (p.path as NSString).lastPathComponent
    return base.isEmpty ? p.name : base
}

func isAgent(_ p: ProcessInfoRow) -> Bool {
    agentExecutables.contains(p.name) || agentExecutables.contains(executableName(p))
}

func agentKind(_ p: ProcessInfoRow) -> String {
    switch executableName(p).lowercased() {
    case "claude", "claude.exe": return "Claude"
    case "codex": return "Codex"
    case let other: return other
    }
}

func displayName(_ p: ProcessInfoRow) -> String {
    let name = executableName(p)
    return name == "plugin-container" ? "pestañas de Firefox" : name
}

func worktreeKey(_ path: String, home: String) -> String? {
    let workspaces = home + "/orca/workspaces/"
    if path.hasPrefix(workspaces) {
        let parts = path.dropFirst(workspaces.count).split(separator: "/")
        if parts.count >= 2 { return "\(parts[0])/\(parts[1])" }
        if parts.count == 1 { return String(parts[0]) }
    }
    let projects = home + "/projects/"
    if path.hasPrefix(projects) {
        let parts = path.dropFirst(projects.count).split(separator: "/")
        guard let first = parts.first else { return nil }
        if first.hasSuffix("-worktrees"), parts.count >= 2 {
            return "\(first.dropLast("-worktrees".count))/\(parts[1])"
        }
        return String(first)
    }
    return nil
}

func appName(_ path: String) -> String? {
    guard let range = path.range(of: ".app/") ?? (path.hasSuffix(".app") ? path.range(of: ".app", options: .backwards) : nil) else {
        return nil
    }
    let name = path[..<range.lowerBound].split(separator: "/").last.map(String.init) ?? ""
    if name.hasPrefix("Orca") { return "Orca" }
    if name.hasPrefix("Firefox") { return "Firefox" }
    return name.isEmpty ? nil : name
}

func group(_ processes: [ProcessInfoRow], home: String) -> (groups: [Group], agents: AgentSummary) {
    var byPid: [Int32: ProcessInfoRow] = [:]
    for p in processes { byPid[p.pid] = p }

    func topmostAgentAncestor(_ p: ProcessInfoRow) -> Int32? {
        var current = p.ppid
        var steps = 0
        var found: Int32?
        while current > 1, steps < 64, let parent = byPid[current] {
            if isAgent(parent) { found = parent.pid }
            current = parent.ppid
            steps += 1
        }
        return found
    }

    var rootOf: [Int32: Int32] = [:]
    var roots: [Int32] = []
    for p in processes {
        if let root = topmostAgentAncestor(p) {
            rootOf[p.pid] = root
        } else if isAgent(p) {
            rootOf[p.pid] = p.pid
            roots.append(p.pid)
        }
    }

    func agentGroupKey(_ p: ProcessInfoRow) -> String {
        if let key = worktreeKey(p.cwd, home: home) { return key }
        if p.cwd == home || p.cwd.isEmpty { return "agentes en ~" }
        return "agentes en \((p.cwd as NSString).lastPathComponent)"
    }

    struct Accumulator {
        var kind: String
        var memoryMB = 0
        var cpuPct = 0.0
        var processCount = 0
        var agents: [Int32: Agent] = [:]
        var members: [ProcessSummary] = []
    }
    var accumulators: [String: Accumulator] = [:]

    func add(_ key: String, kind: String, _ p: ProcessInfoRow) {
        var acc = accumulators[key] ?? Accumulator(kind: kind)
        acc.memoryMB += p.memoryMB
        acc.cpuPct += p.cpuPct
        acc.processCount += 1
        acc.members.append(ProcessSummary(pid: p.pid, name: displayName(p), memoryMB: p.memoryMB, cpuPct: p.cpuPct))
        accumulators[key] = acc
    }

    var agentTrees: [Int32: (memory: Int, cpu: Double, cpuSlow: Double)] = [:]

    for p in processes {
        if p.isSystem {
            add("macOS (sistema)", kind: "system", p)
        } else if let root = rootOf[p.pid], let r = byPid[root] {
            add(agentGroupKey(r), kind: "worktree", p)
            var tree = agentTrees[root] ?? (0, 0, 0)
            tree.memory += p.memoryMB
            tree.cpu += p.cpuPct
            tree.cpuSlow += p.cpuPctSlow
            agentTrees[root] = tree
        } else if let key = worktreeKey(p.path, home: home) ?? worktreeKey(p.cwd, home: home) {
            add(key, kind: "worktree", p)
        } else if let app = appName(p.path) {
            add(app, kind: "app", p)
        } else {
            add("otros procesos", kind: "other", p)
        }
    }

    var summary = AgentSummary(total: 0, working: 0, idle: 0, memoryMB: 0, idleMemoryMB: 0, averageMB: 0)
    for root in roots {
        guard let r = byPid[root], let tree = agentTrees[root] else { continue }
        let active = tree.cpuSlow >= activeAgentCpuPct
        accumulators[agentGroupKey(r)]?.agents[root] = Agent(pid: root, kind: agentKind(r), memoryMB: tree.memory,
                                                              cpuPct: tree.cpu, active: active)
        summary.total += 1
        summary.memoryMB += tree.memory
        if active {
            summary.working += 1
        } else {
            summary.idle += 1
            summary.idleMemoryMB += tree.memory
        }
    }
    summary.averageMB = summary.total > 0 ? summary.memoryMB / summary.total : 0

    let groups = accumulators.map { key, acc in
        Group(name: key, kind: acc.kind, memoryMB: acc.memoryMB, cpuPct: (acc.cpuPct * 10).rounded() / 10,
              processCount: acc.processCount,
              agents: acc.agents.values.sorted { $0.memoryMB > $1.memoryMB },
              top: Array(acc.members.sorted { $0.memoryMB > $1.memoryMB }.prefix(4)))
    }
    .sorted { $0.memoryMB > $1.memoryMB }

    return (Array(groups.prefix(15)), summary)
}
