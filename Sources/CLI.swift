import Foundation

func detailedText(_ s: Snapshot) -> String {
    let m = s.metrics
    let a = s.agents
    var lines: [String] = []
    lines.append("Mac en \(s.level.label) · \(Format.shortTime(Date(timeIntervalSince1970: s.epoch))) (hora de Panamá)\(s.forced ? " · forzado" : "")")
    for reason in s.reasons { lines.append("  • \(reason)") }
    lines.append("Memoria: \(Format.usage(m)) · presión \(Format.pressure(m.pressure)) (macOS puede recuperar el \(m.freePct)%)")
    lines.append(String(format: "Comprimida %.1f GB · swap %.1f GB (%.1f MB/s)", m.compressedGB, m.swapUsedGB, m.swapoutMBs))
    lines.append(String(format: "CPU: %.0f%% (promedio 30 s) · carga %.2f · temperatura %@", m.cpuPct, m.load1, Format.thermal(m.thermal)))
    if !s.topCpu.isEmpty {
        lines.append("Más CPU ahora: " + s.topCpu.map { String(format: "%@ %.0f%%", $0.name, $0.cpuPct) }.joined(separator: ", "))
    }
    lines.append(String(format: "Escritura a disco: %.1f MB/s", m.diskWriteMBs)
                 + (s.topDiskWriters.isEmpty ? "" : " · " + s.topDiskWriters.map { String(format: "%@ %.1f MB/s", $0.name, $0.diskWriteMBs) }.joined(separator: ", ")))
    lines.append("Agentes: \(a.total) abiertos, \(a.working) trabajando, \(a.idle) inactivos · \(Format.memory(a.memoryMB)) en total")
    lines.append("")
    lines.append("Lo que más ocupa:")
    for g in s.groups.prefix(10) {
        lines.append(String(format: "  %@ — %@ · CPU %.0f%% · %d procesos", g.name, Format.memory(g.memoryMB), g.cpuPct, g.processCount))
        for agent in g.agents {
            lines.append("      \(agent.kind) \(agent.active ? "trabajando" : "inactivo") — \(Format.memory(agent.memoryMB)) · PID \(agent.pid)")
        }
        for p in g.top.filter({ p in !g.agents.contains { $0.pid == p.pid } }).prefix(2) where p.memoryMB >= 100 {
            lines.append("      \(p.name) — \(Format.memory(p.memoryMB)) · PID \(p.pid)")
        }
    }
    return lines.joined(separator: "\n")
}

func runCLI(_ args: [String]) -> Int32 {
    switch args.first ?? "check" {
    case "check":
        guard let s = Storage.readSnapshot() else {
            print("Carga de la Mac: sin datos (¿está corriendo MacLoad?). Sigue sin aviso.")
            return 3
        }
        let advice = launchAdvice(s, now: Date())
        print(advice.text)
        return advice.code
    case "status":
        guard let s = Storage.readSnapshot() else {
            print("Sin datos todavía.")
            return 3
        }
        print(detailedText(s))
        return 0
    case "json":
        guard let data = try? Data(contentsOf: Paths.snapshot) else { return 3 }
        FileHandle.standardOutput.write(data + Data([0x0A]))
        return 0
    case "force":
        let value = args.dropFirst().first ?? ""
        if value == "off" {
            try? FileManager.default.removeItem(at: Paths.forced)
            print("Listo, sin nivel forzado.")
            return 0
        }
        guard let level = Level(spanishOrEnglish: value), level != .green else {
            print("Uso: macload force yellow|red [minutos] · macload force off")
            return 64
        }
        let minutes = args.count > 2 ? Double(args[2]) ?? 5 : 5
        let forced = ForcedLevel(level: level, until: Date().timeIntervalSince1970 + minutes * 60)
        if let data = try? JSONEncoder().encode(forced) { try? data.write(to: Paths.forced, options: .atomic) }
        print("Nivel \(level.label) forzado por \(Int(minutes)) min.")
        return 0
    case "dir":
        print(Paths.directory.path)
        return 0
    default:
        print("Uso: macload [check | status | json | force yellow|red [min] | force off | dir]")
        return 64
    }
}
