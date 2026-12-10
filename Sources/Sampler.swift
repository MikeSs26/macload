import Darwin
import Foundation

func cString<T>(_ tuple: T) -> String {
    withUnsafeBytes(of: tuple) { raw in
        String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
    }
}

func sysctlInteger<T: FixedWidthInteger>(_ name: String, _ type: T.Type) -> T {
    var value: T = 0
    var size = MemoryLayout<T>.size
    sysctlbyname(name, &value, &size, nil, 0)
    return value
}

final class Sampler {
    private let host = mach_host_self()
    private let pageSize = UInt64(vm_kernel_page_size)
    private let home = FileManager.default.homeDirectoryForCurrentUser.path
    private let uid = getuid()
    private let machToNanoseconds: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom)
    }()

    private var swapoutSamples: [(t: Double, pages: UInt64)] = []
    private var cpuSamples: [(t: Double, busy: UInt64, total: UInt64)] = []
    private var seriesByPid: [Int32: [(t: Double, ns: Double, written: UInt64)]] = [:]
    private var pathCache: [Int32: (start: UInt64, path: String, cwd: String, t: Double)] = [:]
    private var hysteresis = Hysteresis()

    func sample(thresholds: Thresholds, now: Date = Date()) -> Snapshot {
        let t = now.timeIntervalSince1970
        let processes = readProcesses(t)
        let (groups, agents) = group(processes, home: home)
        let summarize = { (p: ProcessInfoRow) in ProcessSummary(pid: p.pid, name: displayName(p), memoryMB: p.memoryMB, cpuPct: p.cpuPct) }
        let topCpu = processes.sorted { $0.cpuPct > $1.cpuPct }.prefix(3).filter { $0.cpuPct >= 1 }.map(summarize)
        let writers = processes.filter { $0.diskWriteMBs >= 0.5 }.sorted { $0.diskWriteMBs > $1.diskWriteMBs }.prefix(3)
        let topDiskWriters = writers.map { p in ProcessSummary(pid: p.pid, name: displayName(p), memoryMB: p.memoryMB, cpuPct: p.cpuPct, diskWriteMBs: (p.diskWriteMBs * 10).rounded() / 10) }
        let metrics = readMetrics(t, diskWriteMBs: processes.reduce(0) { $0 + $1.diskWriteMBs })

        var (computed, reasons) = classify(metrics, thresholds)
        var forced = false
        if let data = try? Data(contentsOf: Paths.forced),
           let f = try? JSONDecoder().decode(ForcedLevel.self, from: data), f.until > t {
            forced = true
            if f.level > computed { computed = f.level }
            reasons.insert("nivel forzado para prueba", at: 0)
        }
        let level = forced ? computed : hysteresis.apply(computed, now: now, seconds: thresholds.secondsToCalmDown)
        if level > computed, !forced {
            reasons.append("bajando: la última alerta fue hace menos de \(Int(thresholds.secondsToCalmDown)) s")
        }

        return Snapshot(time: Format.isoTime(now), epoch: t, level: level, forced: forced, reasons: reasons,
                        metrics: metrics, agents: agents, groups: groups, topCpu: Array(topCpu),
                        topDiskWriters: Array(topDiskWriters), thresholds: thresholds)
    }

    private func readMetrics(_ t: Double, diskWriteMBs: Double) -> Metrics {
        var vm = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        _ = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }

        let total = sysctlInteger("hw.memsize", UInt64.self)
        let internalPages = UInt64(vm.internal_page_count)
        let purgeable = UInt64(vm.purgeable_count)
        let usedPages = (internalPages > purgeable ? internalPages - purgeable : 0) + UInt64(vm.wire_count) + UInt64(vm.compressor_page_count)

        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0)

        swapoutSamples.append((t, vm.swapouts))
        swapoutSamples.removeAll { t - $0.t > 15 }
        var swapoutMBs = 0.0
        if let first = swapoutSamples.first, t - first.t > 1 {
            swapoutMBs = Double(vm.swapouts &- first.pages) * Double(pageSize) / 1_048_576 / (t - first.t)
        }

        var cpu = host_cpu_load_info()
        var cpuCount = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        _ = withUnsafeMutablePointer(to: &cpu) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(cpuCount)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &cpuCount)
            }
        }
        let busy = UInt64(cpu.cpu_ticks.0) + UInt64(cpu.cpu_ticks.1) + UInt64(cpu.cpu_ticks.3)
        cpuSamples.append((t, busy, busy + UInt64(cpu.cpu_ticks.2)))
        cpuSamples.removeAll { t - $0.t > 30 }
        var cpuPct = 0.0
        if let first = cpuSamples.first, let last = cpuSamples.last, last.total > first.total {
            cpuPct = Double(last.busy - first.busy) / Double(last.total - first.total) * 100
        }

        var loads = [Double](repeating: 0, count: 3)
        getloadavg(&loads, 3)

        let thermal: String
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermal = "normal"
        case .fair: thermal = "fair"
        case .serious: thermal = "serious"
        case .critical: thermal = "critical"
        @unknown default: thermal = "normal"
        }

        let gb = { (bytes: UInt64) in (Double(bytes) / 1_073_741_824 * 10).rounded() / 10 }
        return Metrics(
            pressure: Int(sysctlInteger("kern.memorystatus_vm_pressure_level", Int32.self)),
            freePct: Int(sysctlInteger("kern.memorystatus_level", Int32.self)),
            usedGB: gb(usedPages * pageSize),
            totalGB: gb(total),
            compressedGB: gb(UInt64(vm.compressor_page_count) * pageSize),
            swapUsedGB: gb(swap.xsu_used),
            swapoutMBs: (swapoutMBs * 10).rounded() / 10,
            cpuPct: cpuPct.rounded(),
            load1: (loads[0] * 100).rounded() / 100,
            thermal: thermal,
            diskWriteMBs: (diskWriteMBs * 10).rounded() / 10)
    }

    private func readProcesses(_ t: Double) -> [ProcessInfoRow] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 128)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard count > 0 else { return [] }

        var rows: [ProcessInfoRow] = []
        var seen = Set<Int32>()
        var pathBuffer = [CChar](repeating: 0, count: 4096)

        for pid in pids.prefix(Int(count)) where pid > 0 {
            var bsd = proc_bsdinfo()
            let bsdSize = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, bsdSize) == bsdSize else { continue }
            let isSystem = bsd.pbi_uid != uid

            let cpuNs: Double
            let memoryBytes: UInt64
            var written: UInt64 = 0
            if isSystem {
                var task = proc_taskinfo()
                let taskSize = Int32(MemoryLayout<proc_taskinfo>.size)
                guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, taskSize) == taskSize else { continue }
                cpuNs = Double(task.pti_total_user + task.pti_total_system) * machToNanoseconds
                memoryBytes = task.pti_resident_size
            } else {
                var usage = rusage_info_v4()
                let status = withUnsafeMutablePointer(to: &usage) {
                    $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
                }
                guard status == 0 else { continue }
                cpuNs = Double(usage.ri_user_time + usage.ri_system_time) * machToNanoseconds
                memoryBytes = usage.ri_phys_footprint
                written = usage.ri_diskio_byteswritten
            }

            let start = UInt64(bsd.pbi_start_tvsec)
            let path: String
            let cwd: String
            if let cached = pathCache[pid], cached.start == start, t - cached.t < 30 {
                path = cached.path
                cwd = cached.cwd
            } else {
                let length = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
                path = length > 0 ? String(cString: pathBuffer) : ""
                var vnode = proc_vnodepathinfo()
                let vnodeSize = Int32(MemoryLayout<proc_vnodepathinfo>.size)
                cwd = !isSystem && proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &vnode, vnodeSize) == vnodeSize ? cString(vnode.pvi_cdir.vip_path) : ""
                pathCache[pid] = (start, path, cwd, t)
            }

            var name = cString(bsd.pbi_name)
            if name.isEmpty { name = cString(bsd.pbi_comm) }

            var series = seriesByPid[pid] ?? []
            if let last = series.last, cpuNs < last.ns || written < last.written { series.removeAll() }
            series.append((t, cpuNs, written))
            series.removeAll { t - $0.t > 60 }
            seriesByPid[pid] = series
            seen.insert(pid)

            let recent = series.count >= 2 ? series[series.count - 2] : nil
            let oldest = series.count >= 2 ? series.first : nil
            let cpuPct = { (from: (t: Double, ns: Double, written: UInt64)?) -> Double in
                guard let f = from, t - f.t > 0.5 else { return 0 }
                return (cpuNs - f.ns) / 1e9 / (t - f.t) * 100
            }
            var diskWriteMBs = 0.0
            if let f = series.first(where: { t - $0.t <= 15 }), t - f.t > 0.5 {
                diskWriteMBs = Double(written - f.written) / 1_048_576 / (t - f.t)
            }

            rows.append(ProcessInfoRow(
                pid: pid, ppid: Int32(bsd.pbi_ppid), name: name, path: path, cwd: cwd,
                memoryMB: Int(memoryBytes / 1_048_576),
                cpuPct: (cpuPct(recent) * 10).rounded() / 10,
                cpuPctSlow: cpuPct(oldest),
                diskWriteMBs: diskWriteMBs,
                isSystem: isSystem))
        }
        seriesByPid = seriesByPid.filter { seen.contains($0.key) }
        pathCache = pathCache.filter { seen.contains($0.key) }
        return rows
    }
}
