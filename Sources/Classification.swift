import Foundation

func classify(_ m: Metrics, _ t: Thresholds) -> (Level, [String]) {
    var red: [String] = []
    var yellow: [String] = []

    if m.pressure >= 4 {
        red.append("macOS reporta presión de memoria crítica")
    } else if m.pressure >= 2 {
        yellow.append("macOS reporta presión de memoria")
    }

    if m.freePct <= t.freeRedPct {
        red.append("macOS solo puede recuperar el \(m.freePct)% de la memoria")
    } else if m.freePct <= t.freeYellowPct {
        yellow.append("macOS solo puede recuperar el \(m.freePct)% de la memoria")
    }

    if m.swapoutMBs >= t.swapoutRedMBs {
        red.append(String(format: "escribiendo a swap a %.0f MB/s", m.swapoutMBs))
    } else if m.swapoutMBs >= t.swapoutYellowMBs {
        yellow.append(String(format: "escribiendo a swap a %.1f MB/s", m.swapoutMBs))
    }

    if m.swapUsedGB >= t.swapYellowGB {
        yellow.append(String(format: "swap en %.1f GB", m.swapUsedGB))
    }

    if m.cpuPct >= t.cpuRedPct {
        red.append(String(format: "CPU al %.0f%% sostenido", m.cpuPct))
    } else if m.cpuPct >= t.cpuYellowPct {
        yellow.append(String(format: "CPU al %.0f%% sostenido", m.cpuPct))
    }

    if m.thermal == "critical" {
        red.append("temperatura crítica, macOS está frenando el procesador")
    } else if m.thermal == "serious" {
        yellow.append("temperatura alta, macOS puede frenar el procesador")
    }

    if !red.isEmpty { return (.red, red + yellow) }
    if !yellow.isEmpty { return (.yellow, yellow) }
    return (.green, [])
}

struct Hysteresis {
    var level: Level = .green
    var lowerSince: Date?

    mutating func apply(_ computed: Level, now: Date, seconds: Double) -> Level {
        if computed >= level {
            level = computed
            lowerSince = nil
            return level
        }
        let start = lowerSince ?? now
        lowerSince = start
        if now.timeIntervalSince(start) >= seconds {
            level = computed
            lowerSince = nil
        }
        return level
    }
}

func shouldAlert(new: Level, previous: Level, lastAlert: Date?, now: Date, minutes: Double) -> Bool {
    guard new > previous, new != .green else { return false }
    guard let last = lastAlert else { return true }
    return now.timeIntervalSince(last) >= minutes * 60
}

func topGroupsText(_ s: Snapshot, limit: Int = 3) -> String {
    s.groups.filter { $0.kind != "other" && $0.kind != "system" }.prefix(limit)
        .map { "\($0.name) \(Format.memory($0.memoryMB))" }
        .joined(separator: ", ")
}

func agentsText(_ a: AgentSummary) -> String {
    var text = "\(Format.plural(a.total, "agente abierto", "agentes abiertos"))"
    if a.total > 0 {
        text += " (\(a.working) trabajando"
        if a.idle > 0 { text += ", \(Format.plural(a.idle, "inactivo", "inactivos")) con \(Format.memory(a.idleMemoryMB))" }
        text += ")"
    }
    return text
}

func launchAdvice(_ s: Snapshot, now: Date) -> (code: Int32, text: String) {
    if now.timeIntervalSince1970 - s.epoch > 30 {
        return (3, "Carga de la Mac: sin datos recientes (¿está corriendo MacLoad?). Sigue sin aviso.")
    }
    let a = s.agents
    let agents = agentsText(a)
    var parts: [String] = []

    switch s.level {
    case .green:
        parts.append("Mac en verde: \(Format.usage(s.metrics)), presión de memoria \(Format.pressure(s.metrics.pressure)), \(agents).")
        if a.total >= s.thresholds.suggestedAgents {
            parts.append("Ya llegaste a tu tope sugerido de \(s.thresholds.suggestedAgents) agentes, aunque la Mac aún aguanta.")
        } else {
            parts.append("Hay margen para otro agente.")
        }
    case .yellow, .red:
        parts.append("Mac en \(s.level.label): \(s.reasons.joined(separator: "; ")).")
        parts.append("\(agents.prefix(1).uppercased())\(agents.dropFirst()).")
        let top = topGroupsText(s)
        if !top.isEmpty { parts.append("Lo que más ocupa: \(top).") }
        parts.append("Un agente nuevo suma unos \(Format.memory(a.averageMB > 0 ? a.averageMB : 350)).")
        if s.level == .red {
            let hint = a.idle > 0 ? "cerrar los agentes inactivos o lo que más ocupa" : "cerrar lo que más ocupa"
            parts.append("Antes de lanzar otro conviene \(hint).")
        }
    }
    if s.forced { parts.append("(Nivel forzado para prueba.)") }

    let code: Int32 = s.level == .red ? 2 : s.level == .yellow ? 1 : 0
    return (code, parts.joined(separator: " "))
}
