import Foundation

var failures = 0
func check(_ condition: Bool, _ name: String) {
    print(condition ? "ok    \(name)" : "FAIL  \(name)")
    if !condition { failures += 1 }
}

let calm = Metrics(pressure: 1, freePct: 55, usedGB: 9, totalGB: 16, compressedGB: 1, swapUsedGB: 0.6,
                   swapoutMBs: 0, cpuPct: 20, load1: 1.6, thermal: "normal", diskWriteMBs: 0)
let defaults = Thresholds()

check(classify(calm, defaults).0 == .green, "today's sample is green")

var m = calm
m.pressure = 2
check(classify(m, defaults).0 == .yellow, "kernel warn pressure is yellow")
m.pressure = 4
check(classify(m, defaults).0 == .red, "kernel critical pressure is red")

m = calm
m.freePct = 20
check(classify(m, defaults).0 == .yellow, "20% free is yellow")
m.freePct = 8
check(classify(m, defaults).0 == .red, "8% free is red")

m = calm
m.swapoutMBs = 5
check(classify(m, defaults).0 == .yellow, "5 MB/s swapout is yellow")
m.swapoutMBs = 40
let (swapLevel, swapReasons) = classify(m, defaults)
check(swapLevel == .red && swapReasons.first?.contains("swap") == true, "40 MB/s swapout is red with a reason")

m = calm
m.cpuPct = 95
check(classify(m, defaults).0 == .yellow, "sustained 95% CPU is yellow")
m.thermal = "critical"
check(classify(m, defaults).0 == .red, "critical thermal state is red")

let partial = try! JSONDecoder().decode(Thresholds.self, from: #"{"freeYellowPct": 30}"#.data(using: .utf8)!)
check(partial.freeYellowPct == 30 && partial.freeRedPct == 10, "partial thresholds keep defaults")

var h = Hysteresis()
let t0 = Date(timeIntervalSince1970: 1000)
check(h.apply(.red, now: t0, seconds: 30) == .red, "escalates to red at once")
check(h.apply(.green, now: t0.addingTimeInterval(10), seconds: 30) == .red, "does not calm down before 30 s")
check(h.apply(.green, now: t0.addingTimeInterval(41), seconds: 30) == .green, "calms down after 30 s")
check(h.apply(.yellow, now: t0.addingTimeInterval(42), seconds: 30) == .yellow, "escalates again at once")

check(shouldAlert(new: .yellow, previous: .green, lastAlert: nil, now: t0, minutes: 10), "alerts on green to yellow")
check(!shouldAlert(new: .yellow, previous: .yellow, lastAlert: nil, now: t0, minutes: 10), "no repeat at the same level")
check(!shouldAlert(new: .red, previous: .yellow, lastAlert: t0, now: t0.addingTimeInterval(60), minutes: 10), "respects interval for the same level")
check(shouldAlert(new: .red, previous: .yellow, lastAlert: nil, now: t0, minutes: 10), "yellow to red alerts even after a yellow alert")
check(shouldAlert(new: .red, previous: .yellow, lastAlert: t0, now: t0.addingTimeInterval(700), minutes: 10), "alerts again after the interval")
check(!shouldAlert(new: .green, previous: .red, lastAlert: nil, now: t0, minutes: 10), "no alert when calming down")

let home = "/Users/x"
check(worktreeKey("/Users/x/orca/workspaces/shop-api/checkout-flow/node_modules/esbuild", home: home) == "shop-api/checkout-flow", "Orca worktree")
check(worktreeKey("/Users/x/projects/shop-api-worktrees/fix-x/apps", home: home) == "shop-api/fix-x", "worktree under projects")
check(worktreeKey("/Users/x/projects/shop-api", home: home) == "shop-api", "main checkout")
check(worktreeKey("/tmp", home: home) == nil, "unrelated path")
check(appName("/Applications/Firefox.app/Contents/MacOS/plugin-container.app/Contents/MacOS/plugin-container") == "Firefox", "Firefox tab counts as Firefox")
check(appName("/Users/x/Library/Application Support/orca/daemon-host/x/Orca Agents.app/Contents/MacOS/Orca") == "Orca", "terminal daemon counts as Orca")

func proc(_ pid: Int32, _ ppid: Int32, _ name: String, path: String = "", cwd: String = "", mb: Int, cpu: Double = 0) -> ProcessInfoRow {
    ProcessInfoRow(pid: pid, ppid: ppid, name: name, path: path, cwd: cwd, memoryMB: mb, cpuPct: cpu, cpuPctSlow: cpu,
                   diskWriteMBs: 0, isSystem: name == "WindowServer")
}
let processes = [
    proc(10, 1, "Orca", path: "/Applications/Orca.app/Contents/MacOS/Orca", mb: 400),
    proc(11, 10, "orca-provider-exec", path: "/Applications/Orca.app/Contents/MacOS/orca-provider-exec", mb: 1),
    proc(12, 11, "claude", path: "/opt/homebrew/bin/claude", cwd: "/Users/x/orca/workspaces/shop-api/checkout-flow", mb: 300, cpu: 8),
    proc(13, 12, "node", path: "/opt/homebrew/bin/node", cwd: "/Users/x/orca/workspaces/shop-api/checkout-flow", mb: 120),
    proc(14, 12, "claude", path: "/opt/homebrew/bin/claude", cwd: "/Users/x/orca/workspaces/shop-api/checkout-flow", mb: 50),
    proc(20, 1, "esbuild", path: "/Users/x/orca/workspaces/shop-api/checkout-flow/node_modules/esbuild", cwd: "/", mb: 1000),
    proc(30, 10, "claude", path: "/opt/homebrew/bin/claude", cwd: "/Users/x/projects/docs-site", mb: 250, cpu: 0.1),
    proc(40, 1, "firefox", path: "/Applications/Firefox.app/Contents/MacOS/firefox", mb: 300),
    proc(50, 1, "WindowServer", path: "/System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer", mb: 50, cpu: 55),
    proc(41, 40, "plugin-container", path: "/Applications/Firefox.app/Contents/MacOS/plugin-container.app/Contents/MacOS/plugin-container", mb: 600),
]
let (groups, summary) = group(processes, home: home)
let checkoutFlow = groups.first { $0.name == "shop-api/checkout-flow" }
check(summary.total == 2, "a claude child of another claude is not a separate agent")
check(summary.working == 1 && summary.idle == 1, "working vs idle by CPU")
check(summary.idleMemoryMB == 250, "idle agents memory")
check(checkoutFlow?.memoryMB == 1470, "worktree sums agent, its children and the detached dev server")
check(checkoutFlow?.agents.first?.memoryMB == 470, "agent memory includes its process tree")
check(checkoutFlow?.agents.first?.kind == "Claude", "agent kind label")
check(groups.first { $0.name == "Firefox" }?.memoryMB == 900, "Firefox sums its tabs")
check(groups.first?.name == "shop-api/checkout-flow", "sorted by memory")
check(groups.first { $0.kind == "system" }?.top.first?.name == "WindowServer", "system processes are grouped as macOS")
check(summary.total == 2, "system processes never count as agents")

func snapshot(_ level: Level, reasons: [String], epoch: Double) -> Snapshot {
    Snapshot(time: "", epoch: epoch, level: level, forced: false, reasons: reasons, metrics: calm, agents: summary,
             groups: groups, topCpu: [], topDiskWriters: [], thresholds: defaults)
}
let now = Date(timeIntervalSince1970: 5000)
let green = launchAdvice(snapshot(.green, reasons: [], epoch: 4995), now: now)
check(green.code == 0 && green.text.contains("margen"), "check on green")
let red = launchAdvice(snapshot(.red, reasons: ["macOS solo puede recuperar el 8% de la memoria"], epoch: 4995), now: now)
check(red.code == 2 && red.text.contains("inactivos") && red.text.contains("shop-api/checkout-flow"), "check on red suggests what to close")
let stale = launchAdvice(snapshot(.red, reasons: [], epoch: 4000), now: now)
check(stale.code == 3, "stale state never blocks")
print(red.text)

print(failures == 0 ? "\nAll good." : "\n\(failures) failures.")
exit(failures == 0 ? 0 : 1)
