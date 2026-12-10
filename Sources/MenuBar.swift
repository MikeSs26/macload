import AppKit
import UserNotifications

final class MenuBarController: NSObject, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private let sampler = Sampler()
    private let queue = DispatchQueue(label: "macload.sampling", qos: .utility)
    private var latest: Snapshot?
    private var previousLevel: Level = .green
    private var lastAlert: [Level: Date] = [:]
    private var lastHistoryWrite = Date.distantPast
    private var sampling = false
    private var timer: Timer?
    private var pressureSource: DispatchSourceMemoryPressure?

    func start() {
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        statusItem.button?.title = "● …"

        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }

        takeSample()
        let t = Timer(timeInterval: 3, repeats: true) { [weak self] _ in self?.takeSample() }
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
        timer = t

        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in self?.takeSample() }
        source.resume()
        pressureSource = source
    }

    private func takeSample() {
        guard !sampling else { return }
        sampling = true
        queue.async { [weak self] in
            guard let self else { return }
            let snapshot = self.sampler.sample(thresholds: Storage.readThresholds())
            Storage.writeSnapshot(snapshot)
            let now = Date()
            if now.timeIntervalSince(self.lastHistoryWrite) >= 15 || snapshot.level != self.previousLevel {
                Storage.appendHistory(snapshot)
                self.lastHistoryWrite = now
            }
            DispatchQueue.main.async {
                self.apply(snapshot, now: now)
                self.sampling = false
            }
        }
    }

    private func apply(_ s: Snapshot, now: Date) {
        latest = s
        if s.level != previousLevel {
            queue.async { Storage.appendEvent(s) }
        }
        if shouldAlert(new: s.level, previous: previousLevel, lastAlert: lastAlert[s.level], now: now,
                       minutes: s.thresholds.minutesBetweenAlerts) {
            notify(s)
            lastAlert[s.level] = now
        }
        previousLevel = s.level
        drawTitle(s)
    }

    private func color(_ level: Level) -> NSColor {
        switch level {
        case .green: return .systemGreen
        case .yellow: return .systemOrange
        case .red: return .systemRed
        }
    }

    private func drawTitle(_ s: Snapshot) {
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        let title = NSMutableAttributedString(string: "●", attributes: [.foregroundColor: color(s.level), .font: font])
        title.append(NSAttributedString(string: String(format: " %.1f/%.0f GB · %d", s.metrics.usedGB, s.metrics.totalGB, s.agents.total), attributes: [.font: font]))
        statusItem.button?.attributedTitle = title
        statusItem.button?.toolTip = launchAdvice(s, now: Date()).text
    }

    private func notify(_ s: Snapshot) {
        let title = s.level == .red ? "Mac en rojo: se va a poner lenta" : "Mac en amarillo"
        var body = s.reasons.joined(separator: "; ")
        let top = topGroupsText(s)
        if !top.isEmpty { body += ". Lo que más ocupa: \(top)" }
        if s.agents.idle > 0 {
            body += ". \(Format.plural(s.agents.idle, "agente inactivo", "agentes inactivos")) con \(Format.memory(s.agents.idleMemoryMB))"
        }

        UNUserNotificationCenter.current().getNotificationSettings { settings in
            if settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional {
                let content = UNMutableNotificationContent()
                content.title = title
                content.body = body
                if s.level == .red { content.sound = .default }
                UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
            } else {
                let escape = { (text: String) in text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                process.arguments = ["-e", "display notification \"\(escape(body))\" with title \"\(escape(title))\""]
                try? process.run()
            }
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let s = latest else {
            menu.addItem(row("Midiendo…"))
            addActions(menu)
            return
        }
        let m = s.metrics
        let a = s.agents

        let header = NSMutableAttributedString(string: "● ", attributes: [.foregroundColor: color(s.level)])
        header.append(NSAttributedString(
            string: "Mac en \(s.level.label)\(s.forced ? " (forzado)" : "") · \(Format.shortTime(Date(timeIntervalSince1970: s.epoch)))",
            attributes: [.font: NSFont.boldSystemFont(ofSize: NSFont.systemFontSize), .foregroundColor: NSColor.labelColor]))
        let headerItem = NSMenuItem()
        headerItem.attributedTitle = header
        menu.addItem(headerItem)
        for reason in s.reasons { menu.addItem(row("   \(reason)", secondary: true)) }

        menu.addItem(.separator())
        menu.addItem(row("Memoria: \(Format.usage(m)) · presión \(Format.pressure(m.pressure))"))
        menu.addItem(row("   macOS puede recuperar el \(m.freePct)% sin trabarse", secondary: true))
        menu.addItem(row(String(format: "Swap %.1f GB (%.1f MB/s) · comprimida %.1f GB", m.swapUsedGB, m.swapoutMBs, m.compressedGB), secondary: true))
        menu.addItem(row(String(format: "CPU %.0f%% · carga %.1f · temperatura %@", m.cpuPct, m.load1, Format.thermal(m.thermal)), secondary: true))
        if !s.topCpu.isEmpty {
            menu.addItem(row("   Más CPU: " + s.topCpu.map { String(format: "%@ %.0f%%", $0.name, $0.cpuPct) }.joined(separator: ", "), secondary: true))
        }
        let writers = s.topDiskWriters.map { String(format: "%@ %.1f MB/s", $0.name, $0.diskWriteMBs) }.joined(separator: ", ")
        menu.addItem(row(String(format: "Disco: escribiendo %.1f MB/s", m.diskWriteMBs) + (writers.isEmpty ? "" : " · \(writers)"), secondary: true))
        menu.addItem(row("Agentes: \(a.total) abiertos · \(a.working) trabajando · \(a.idle) inactivos"))
        if a.idle > 0 {
            menu.addItem(row("   Los inactivos ocupan \(Format.memory(a.idleMemoryMB))", secondary: true))
        }

        menu.addItem(.separator())
        menu.addItem(row("Lo que más ocupa", secondary: true))
        for g in s.groups.prefix(10) {
            var text = "\(g.name) — \(Format.memory(g.memoryMB))"
            if g.cpuPct >= 5 { text += String(format: " · CPU %.0f%%", g.cpuPct) }
            if !g.agents.isEmpty { text += " · \(Format.plural(g.agents.count, "agente", "agentes"))" }
            let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
            item.attributedTitle = NSAttributedString(string: text, attributes: [.foregroundColor: NSColor.labelColor])
            let submenu = NSMenu()
            submenu.autoenablesItems = false
            for agent in g.agents {
                submenu.addItem(row("\(agent.kind) \(agent.active ? "trabajando" : "inactivo") — \(Format.memory(agent.memoryMB)) · PID \(agent.pid)"))
            }
            for p in g.top where !g.agents.contains(where: { $0.pid == p.pid }) {
                submenu.addItem(row("\(p.name) — \(Format.memory(p.memoryMB)) · PID \(p.pid)", secondary: true))
            }
            submenu.addItem(row("\(g.processCount) procesos en total", secondary: true))
            item.submenu = submenu
            menu.addItem(item)
        }
        addActions(menu)
    }

    private func addActions(_ menu: NSMenu) {
        menu.addItem(.separator())
        for (title, action, key) in [("Abrir Monitor de Actividad", #selector(openActivityMonitor), ""),
                                     ("Abrir historial", #selector(openDataFolder), ""),
                                     ("Salir de MacLoad", #selector(quit), "q")] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            menu.addItem(item)
        }
    }

    private func row(_ text: String, secondary: Bool = false) -> NSMenuItem {
        let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        item.attributedTitle = NSAttributedString(string: text, attributes: [
            .foregroundColor: secondary ? NSColor.secondaryLabelColor : NSColor.labelColor,
            .font: NSFont.menuFont(ofSize: secondary ? NSFont.smallSystemFontSize + 1 : 0),
        ])
        return item
    }

    @objc private func openActivityMonitor() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
    }

    @objc private func openDataFolder() {
        NSWorkspace.shared.open(Paths.directory)
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
