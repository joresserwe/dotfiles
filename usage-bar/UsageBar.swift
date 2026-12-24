import AppKit
import IOKit
import WebKit

struct Options {
    var webRoots: [URL] = []

    init(_ args: [String]) {
        var it = args.dropFirst().makeIterator()
        while let flag = it.next() {
            guard let value = it.next() else { break }
            if flag == "--web" { webRoots.append(URL(fileURLWithPath: (value as NSString).expandingTildeInPath)) }
        }
    }

    func file(_ name: String) -> Data? {
        webRoots.lazy.compactMap { try? Data(contentsOf: $0.appendingPathComponent(name)) }.first
    }
}

final class FileScheme: NSObject, WKURLSchemeHandler {
    static let name = "usagebar"
    let options: Options

    init(_ options: Options) { self.options = options }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        let parts = url.path.split(separator: "/").map(String.init)
        let body = parts.isEmpty || parts.contains(where: { $0.hasPrefix(".") }) ? nil : options.file(parts.joined(separator: "/"))
        let ext = url.pathExtension.lowercased()
        let type: String
        switch ext {
        case "html": type = "text/html; charset=utf-8"
        case "css": type = "text/css; charset=utf-8"
        case "js": type = "text/javascript; charset=utf-8"
        case "woff2": type = "font/woff2"
        default: type = "application/octet-stream"
        }
        let cacheControl = (ext == "woff2" || ext == "css" || ext == "js") ? "max-age=3600" : "no-store"
        let response = HTTPURLResponse(url: url, statusCode: body == nil ? 404 : 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": type, "Cache-Control": cacheControl])!
        task.didReceive(response)
        task.didReceive(body ?? Data())
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

final class Relay: NSObject, WKScriptMessageHandler {
    let handle: (WKScriptMessage) -> Void
    init(_ handle: @escaping (WKScriptMessage) -> Void) { self.handle = handle }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) { handle(message) }
}

final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

func cString<T>(_ tuple: T) -> String {
    withUnsafeBytes(of: tuple) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
}

final class Sampler {
    private var lastTicks: [UInt32]?
    private var lastIO: (net: (UInt64, UInt64)?, disk: (UInt64, UInt64)?, at: UInt64)?
    private var netBuffer = [UInt8](repeating: 0, count: 16384)

    func io() -> [Any] {
        let now = DispatchTime.now().uptimeNanoseconds
        let net = networkBytes(), disk = diskBytes()
        defer { lastIO = (net, disk, now) }
        guard let last = lastIO else { return [NSNull(), NSNull(), NSNull(), NSNull()] }
        let seconds = Double(now - last.at) / 1e9
        return rate(net, last.net, seconds) + rate(disk, last.disk, seconds)
    }

    func rate(_ now: (UInt64, UInt64)?, _ last: (UInt64, UInt64)?, _ seconds: Double) -> [Any] {
        guard let now, let last, seconds > 0, now.0 >= last.0, now.1 >= last.1 else { return [NSNull(), NSNull()] }
        return [Double(now.0 - last.0) / seconds, Double(now.1 - last.1) / seconds]
    }

    func networkBytes() -> (UInt64, UInt64)? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, 6, nil, &length, nil, 0) == 0, length > 0 else { return nil }
        if netBuffer.count < length {
            netBuffer = [UInt8](repeating: 0, count: max(length, netBuffer.count * 2))
        }
        guard sysctl(&mib, 6, &netBuffer, &length, nil, 0) == 0 else { return nil }
        var received: UInt64 = 0, sent: UInt64 = 0, offset = 0
        netBuffer.withUnsafeBytes { raw in
            while offset + MemoryLayout<if_msghdr>.size <= length {
                let header = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                if Int32(header.ifm_type) == RTM_IFINFO2 {
                    let info = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    if info.ifm_flags & IFF_LOOPBACK == 0 {
                        received += info.ifm_data.ifi_ibytes
                        sent += info.ifm_data.ifi_obytes
                    }
                }
                guard header.ifm_msglen > 0 else { break }
                offset += Int(header.ifm_msglen)
            }
        }
        return (received, sent)
    }

    func diskBytes() -> (UInt64, UInt64)? {
        var drivers: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &drivers) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(drivers) }
        var read: UInt64 = 0, written: UInt64 = 0
        while case let driver = IOIteratorNext(drivers), driver != 0 {
            defer { IOObjectRelease(driver) }
            let stats = IORegistryEntryCreateCFProperty(driver, "Statistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any]
            read += (stats?["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
            written += (stats?["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
        }
        return (read, written)
    }


    func cpu() -> Double? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let ticks = [info.cpu_ticks.0, info.cpu_ticks.1, info.cpu_ticks.2, info.cpu_ticks.3]
        defer { lastTicks = ticks }
        guard let lastTicks else { return nil }
        let delta = zip(ticks, lastTicks).map { Double($0 &- $1) }
        let total = delta.reduce(0, +)
        guard total > 0 else { return nil }
        return (delta[Int(CPU_STATE_USER)] + delta[Int(CPU_STATE_SYSTEM)] + delta[Int(CPU_STATE_NICE)]) / total * 100
    }

    static func vm() -> vm_statistics64? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        return result == KERN_SUCCESS ? stats : nil
    }

    static func memoryParts() -> (used: Double, compressed: Double, cached: Double, free: Double)? {
        guard let s = vm() else { return nil }
        let page = Double(vm_kernel_page_size)
        let total = Double(ProcessInfo.processInfo.physicalMemory)
        let used = (Double(s.internal_page_count) - Double(s.purgeable_count) + Double(s.wire_count)) * page
        let compressed = Double(s.compressor_page_count) * page
        let cached = (Double(s.external_page_count) + Double(s.purgeable_count)) * page
        return (used, compressed, cached, max(0, total - used - compressed - cached))
    }

    func memory() -> Double? {
        guard let parts = Self.memoryParts() else { return nil }
        return (parts.used + parts.compressed) / Double(ProcessInfo.processInfo.physicalMemory) * 100
    }

    func gpu() -> Double? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var best: Double?
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            let stats = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any]
            if let value = (stats?["Device Utilization %"] as? NSNumber)?.doubleValue {
                best = max(best ?? 0, value)
            }
        }
        return best
    }
}

struct RunningApp {
    let name: String
    let bundle: String?
    let regular: Bool
}

final class ProcessSampler {
    let cores = Double(ProcessInfo.processInfo.activeProcessorCount)
    let ticksToNanos: Double = {
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        return Double(base.numer) / Double(base.denom)
    }()
    let me = getuid()
    let home = NSHomeDirectory()
    var lastAt: UInt64 = 0
    var lastCPU: [Int32: (identity: String, nanos: Double)] = [:]
    var lastGPU: [Int32: Double] = [:]
    var ports: [Int32: [Int]] = [:]
    var portsAt: UInt64 = 0
    var projects: [String: String] = [:]
    var names: [Int32: (identity: String, name: String)] = [:]
    var kernel: (nanos: Double, at: UInt64)?
    var kernelRow: [Any]?
    var volumesAt: UInt64 = 0
    var volumes: [[Any]] = []
    var iconCache: [String: String] = [:]
    var mainExecutables: [String: String] = [:]
    var sentIcons: Set<String> = []
    var pathBuffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
    var paths: [Int32: (key: String, path: String)] = [:]
    var cwds: [Int32: (identity: String, cwd: String?, at: UInt64)] = [:]

    static func runCapture(_ executable: String, _ arguments: [String]) -> Data? {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: executable)
        task.arguments = arguments
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        task.terminationHandler = { _ in done.signal() }
        do {
            try task.run()
        } catch {
            task.terminationHandler = nil
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        done.wait()
        return data
    }

    func psTable() -> [Int32: (uid: uid_t, nanos: Double, rss: Double, comm: String)] {
        guard let data = Self.runCapture("/bin/ps", ["-axo", "pid=,uid=,time=,rss=,comm="]) else { return [:] }
        var table: [Int32: (uid_t, Double, Double, String)] = [:]
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let f = line.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
            guard f.count == 5, let pid = Int32(f[0]), let uid = uid_t(f[1]), let rss = Double(f[3]) else { continue }
            table[pid] = (uid, Self.seconds(f[2]) * 1e9, rss * 1024, String(f[4]))
        }
        return table
    }

    static func seconds(_ clock: Substring) -> Double {
        clock.split(separator: ":").reduce(0.0) { $0 * 60 + (Double($1) ?? 0) }
    }

    static func bytes(_ size: Substring) -> Double {
        let units: [Character: Double] = ["B": 1, "K": 0x1p10, "M": 0x1p20, "G": 0x1p30, "T": 0x1p40]
        let trimmed = size.trimmingCharacters(in: CharacterSet(charactersIn: "+-"))
        guard let unit = trimmed.last, let scale = units[unit], let value = Double(trimmed.dropLast()) else { return 0 }
        return value * scale
    }

    func kernelTask(_ now: UInt64) -> [Any]? {
        guard let data = Self.runCapture("/usr/bin/top", ["-l", "1", "-F", "-R", "-pid", "0", "-stats", "pid,time,mem"]) else { return nil }
        guard let line = String(decoding: data, as: UTF8.self).split(separator: "\n").last(where: { $0.hasPrefix("0 ") }) else { return nil }
        let f = line.split(separator: " ", omittingEmptySubsequences: true)
        guard f.count >= 3 else { return nil }
        let nanos = Self.seconds(f[1]) * 1e9
        var cpu: Any = NSNull()
        if let kernel, now > kernel.at {
            cpu = (max(0, nanos - kernel.nanos) / Double(now - kernel.at) / cores * 100 * 100).rounded() / 100
        }
        kernel = (nanos, now)
        return ["kernel_task", NSNull(), 0, "system", cpu, Self.bytes(f[2]) / Double(1 << 30), NSNull(),
                NSNull(), NSNull(), NSNull(), "kernel_task", []]
    }

    func commandName(_ pid: Int32, identity: String) -> String? {
        if let known = names[pid], known.identity == identity { return known.name }
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var index = MemoryLayout<Int32>.size
        while index < size, buffer[index] != 0 { index += 1 }
        while index < size, buffer[index] == 0 { index += 1 }
        let start = index
        while index < size, buffer[index] != 0 { index += 1 }
        var name = (String(decoding: buffer[start..<index], as: UTF8.self) as NSString).lastPathComponent
        if name.hasPrefix("-") { name.removeFirst() }
        guard !name.isEmpty else { return nil }
        names[pid] = (identity, name)
        return name
    }

    static func birth(_ pid: Int32) -> (birth: String, uid: uid_t)? {
        var info = proc_bsdinfo()
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0 else { return nil }
        return ("\(info.pbi_start_tvsec).\(info.pbi_start_tvusec)", info.pbi_uid)
    }

    func gpuTimes() -> [Int32: Double] {
        var times: [Int32: Double] = [:]
        var accelerators: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &accelerators) == KERN_SUCCESS else { return times }
        defer { IOObjectRelease(accelerators) }
        while case let accelerator = IOIteratorNext(accelerators), accelerator != 0 {
            defer { IOObjectRelease(accelerator) }
            var clients: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(accelerator, kIOServicePlane, &clients) == KERN_SUCCESS else { continue }
            while case let client = IOIteratorNext(clients), client != 0 {
                defer { IOObjectRelease(client) }
                guard let creator = IORegistryEntryCreateCFProperty(client, "IOUserClientCreator" as CFString, kCFAllocatorDefault, 0)?
                        .takeRetainedValue() as? String,
                      let pid = Int32(creator.dropFirst(4).prefix(while: \.isNumber)),
                      let usage = IORegistryEntryCreateCFProperty(client, "AppUsage" as CFString, kCFAllocatorDefault, 0)?
                        .takeRetainedValue() as? [[String: Any]] else { continue }
                times[pid, default: 0] += usage.reduce(0) { $0 + (($1["accumulatedGPUTime"] as? NSNumber)?.doubleValue ?? 0) }
            }
            IOObjectRelease(clients)
        }
        return times
    }

    func listeningPorts(_ pid: Int32) -> [Int] {
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return [] }
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / MemoryLayout<proc_fdinfo>.stride + 16)
        let used = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * MemoryLayout<proc_fdinfo>.stride))
        guard used > 0 else { return [] }
        var found = Set<Int>()
        for fd in fds.prefix(Int(used) / MemoryLayout<proc_fdinfo>.stride) where fd.proc_fdtype == PROX_FDTYPE_SOCKET {
            var socket = socket_fdinfo()
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &socket, Int32(MemoryLayout<socket_fdinfo>.size)) > 0,
                  socket.psi.soi_kind == SOCKINFO_TCP,
                  socket.psi.soi_proto.pri_tcp.tcpsi_state == TSI_S_LISTEN else { continue }
            found.insert(Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: socket.psi.soi_proto.pri_tcp.tcpsi_ini.insi_lport))))
        }
        return found.sorted()
    }

    func workingDirectory(_ pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, Int32(MemoryLayout<proc_vnodepathinfo>.size)) > 0 else { return nil }
        let path = cString(info.pvi_cdir.vip_path)
        return path.isEmpty ? nil : path
    }

    func cachedWorkingDirectory(_ pid: Int32, identity: String, now: UInt64) -> String? {
        if let hit = cwds[pid], hit.identity == identity, now - hit.at <= 5_000_000_000 {
            return hit.cwd
        }
        let cwd = workingDirectory(pid)
        cwds[pid] = (identity, cwd, now)
        return cwd
    }

    func project(_ cwd: String) -> String {
        if let known = projects[cwd] { return known }
        if projects.count > 4096 { projects.removeAll() }
        let files = FileManager.default
        let markers = ["package.json", "pyproject.toml", "Cargo.toml", "go.mod", "Package.swift", "pom.xml", "build.gradle", "build.gradle.kts"]
        let vendored: Set<String> = ["node_modules", "site-packages", ".gradle", ".m2", ".cargo", ".cache"]
        var found = "", marked: String?
        var dir = cwd
        while dir.hasPrefix(home + "/") {
            if files.fileExists(atPath: dir + "/.git") { found = projectName(dir); break }
            if marked == nil, !dir.split(separator: "/").contains(where: { vendored.contains(String($0)) }),
               markers.contains(where: { files.fileExists(atPath: dir + "/" + $0) }) {
                marked = dir
            }
            dir = (dir as NSString).deletingLastPathComponent
        }
        if found.isEmpty, let marked { found = projectName(marked) }
        projects[cwd] = found
        return found
    }

    func projectName(_ dir: String) -> String {
        let parts = dir.dropFirst(home.count + 1).split(separator: "/")
        return parts.count >= 3 ? "\(parts[parts.count - 2]) / \(parts[parts.count - 1])" : (dir as NSString).lastPathComponent
    }

    func mainExecutable(_ bundle: String) -> String {
        if let known = mainExecutables[bundle] { return known }
        let path = Bundle(path: bundle)?.executablePath ?? ""
        mainExecutables[bundle] = path
        return path
    }

    static func outerBundle(_ path: String) -> String? {
        guard let range = path.range(of: ".app/") else { return nil }
        return String(path[..<range.lowerBound]) + ".app"
    }

    func icon(_ bundle: String) -> String? {
        if let cached = iconCache[bundle] { return cached }
        let image = NSWorkspace.shared.icon(forFile: bundle)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        guard let rep else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: 32, height: 32))
        NSGraphicsContext.restoreGraphicsState()
        let encoded = rep.representation(using: .png, properties: [:])?.base64EncodedString()
        iconCache[bundle] = encoded
        return encoded
    }

    static func mountedVolumes() -> [[Any]] {
        let keys: Set<URLResourceKey> = [.volumeLocalizedNameKey, .volumeIsReadOnlyKey, .volumeTotalCapacityKey,
                                         .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { url in
            guard (try? url.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal == true,
                  let info = try? url.resourceValues(forKeys: keys), info.volumeIsReadOnly != true,
                  let total = info.volumeTotalCapacity, total > 0 else { return nil }
            // Volumes other than APFS and HFS+ report 0 for the important-usage capacity.
            let important = info.volumeAvailableCapacityForImportantUsage ?? 0
            let free = important > 0 ? important : Int64(info.volumeAvailableCapacity ?? 0)
            return [info.volumeLocalizedName ?? url.lastPathComponent, total, free, url.path]
        }
    }

    func sample(apps: [Int32: RunningApp], open: Bool, trail: [[String: Any]]) -> [String: Any] {
        let now = DispatchTime.now().uptimeNanoseconds
        let wall = lastAt == 0 ? 0 : Double(now - lastAt)
        lastAt = now
        let table = psTable()
        let gpu = gpuTimes()
        let refreshPorts = now - portsAt > 5_000_000_000
        if refreshPorts { portsAt = now; ports = [:] }
        var nextCPU: [Int32: (String, Double)] = [:]
        if open, refreshPorts || kernel == nil { kernelRow = kernelTask(now) }
        if !open { kernelRow = nil; kernel = nil }
        var rows: [[Any]] = []
        var icons: [String: String] = [:]
        let gib = Double(1 << 30)

        for (pid, ps) in table {
            let isMine = ps.uid == me
            let owner = isMine ? Self.birth(pid) : nil
            let pathKey = isMine ? (owner?.birth ?? ps.comm) : "u\(ps.uid):\(ps.comm)"
            let path: String
            if let cached = paths[pid], cached.key == pathKey {
                path = cached.path
            } else {
                var resolved = ps.comm
                if proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count)) > 0 {
                    resolved = String(cString: pathBuffer)
                }
                paths[pid] = (pathKey, resolved)
                path = resolved
            }
            var nanos = ps.nanos, memory = ps.rss
            if isMine {
                var usage = rusage_info_v4()
                let readable = withUnsafeMutablePointer(to: &usage) {
                    $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
                } == 0
                if readable {
                    nanos = Double(usage.ri_user_time + usage.ri_system_time) * ticksToNanos
                    memory = Double(usage.ri_phys_footprint)
                }
            }
            let identity = owner?.birth ?? path
            nextCPU[pid] = (identity, nanos)
            var cpu: Any = NSNull()
            if wall > 0, let last = lastCPU[pid], last.identity == identity {
                cpu = (max(0, nanos - last.nanos) / wall / cores * 100 * 100).rounded() / 100
            }
            var gpuShare: Any = NSNull()
            if wall > 0, let total = gpu[pid] {
                gpuShare = lastGPU[pid].map { (min(100, max(0, total - $0) / wall * 100) * 10).rounded() / 10 } ?? 0.0
            } else if !gpu.isEmpty {
                gpuShare = 0.0
            }
            let app = apps[pid]
            let bundle = app?.bundle ?? Self.outerBundle(path)
            let name = (app?.regular == true ? app?.name : nil) ?? (isMine ? commandName(pid, identity: identity) : nil) ?? (path as NSString).lastPathComponent
            let systemPath = ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/"].contains { path.hasPrefix($0) }
            let kind = app?.regular == true ? "app" : !isMine || systemPath ? "system" : "background"
            var project: Any = NSNull()
            if isMine, kind != "app", let cwd = cachedWorkingDirectory(pid, identity: identity, now: now) {
                let found = self.project(cwd)
                if !found.isEmpty { project = found }
            }
            if refreshPorts, isMine {
                let open = listeningPorts(pid)
                if !open.isEmpty { ports[pid] = open }
            }
            if open, let bundle, !sentIcons.contains(path), let png = icon(bundle) {
                icons[path] = png
                sentIcons.insert(path)
            }
            let canAct = owner != nil && isMine && pid != getpid()
            rows.append([name, bundle.map { $0 == path ? NSNull() : $0 as Any } ?? NSNull(), pid, kind, cpu, memory / gib, gpuShare,
                         canAct ? owner!.birth : NSNull(), NSNull(), project, path, ports[pid] ?? []])
        }
        lastCPU = nextCPU
        names = names.filter { nextCPU[$0.key] != nil }
        paths = paths.filter { nextCPU[$0.key] != nil }
        cwds = cwds.filter { nextCPU[$0.key] != nil }
        if let kernelRow { rows.append(kernelRow) }
        lastGPU = gpu
        let main = { (row: [Any]) -> Bool in
            guard let bundle = row[1] as? String else { return false }
            return self.mainExecutable(bundle) == row[10] as? String
        }
        rows.sort { a, b in
            let appA = (a[3] as! String) == "app", appB = (b[3] as! String) == "app"
            if appA != appB { return appA }
            let mainA = main(a), mainB = main(b)
            if mainA != mainB { return mainA }
            return (a[10] as! String).count < (b[10] as! String).count
        }

        if volumesAt == 0 || now - volumesAt > 10_000_000_000 {
            volumesAt = now
            volumes = Self.mountedVolumes()
        }
        let parts = Sampler.memoryParts()
        let memory = parts.map { [$0.used, $0.compressed, $0.cached, $0.free].map { $0 / gib } } ?? [0, 0, 0, 0]
        return [
            "trail": trail,
            "windows": ["rows": rows, "sample": trail.last?["values"] ?? [], "memory": memory, "volumes": volumes,
                        "memoryLabels": ["사용 중", "압축됨", "캐시", "빈 공간"], "icons": icons],
            "wsl": ["installed": [], "running": []],
            "guests": [],
        ]
    }
}

final class Controller: NSObject, NSApplicationDelegate {
    static let labels = ["CPU", "RAM", "GPU"]
    static let darkColors = [
        NSColor(srgbRed: 100 / 255, green: 210 / 255, blue: 1, alpha: 1),
        NSColor(srgbRed: 48 / 255, green: 209 / 255, blue: 88 / 255, alpha: 1),
        NSColor(srgbRed: 191 / 255, green: 90 / 255, blue: 242 / 255, alpha: 1),
    ]
    static let lightColors = [
        NSColor(srgbRed: 10 / 255, green: 132 / 255, blue: 200 / 255, alpha: 1),
        NSColor(srgbRed: 31 / 255, green: 157 / 255, blue: 72 / 255, alpha: 1),
        NSColor(srgbRed: 154 / 255, green: 63 / 255, blue: 208 / 255, alpha: 1),
    ]
    let options: Options
    let scheme: FileScheme
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let sampler = Sampler()
    let processes = ProcessSampler()
    let queue = DispatchQueue(label: "usage-bar.processes", qos: .utility)
    var values: [Double?] = [nil, nil]
    var trail: [[String: Any]] = []
    var timer: Timer?
    var timerInterval: TimeInterval = 0
    var screensSleeping = false
    var sampling = false
    var nextProcessSample = Date.distantPast
    struct BarSignature: Equatable {
        let cpu: Int?
        let mem: Int?
        let isDark: Bool
    }
    var panel: KeyPanel?
    var panelView: WKWebView?
    var panelReady = false
    var panelLoadID = 0
    var pendingSampleJSON: String?
    var panelUnloadTask: DispatchWorkItem?
    var lastBar: BarSignature?
    let meterLayer = CALayer()
    var toneWatch: NSKeyValueObservation?
    var clickPoint: NSPoint?
    var outsideClicks: Any?
    static let caption = NSFont.systemFont(ofSize: 7.5, weight: .semibold)
    static let digits = NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .bold)
    static let darkLabels: [(text: NSAttributedString, size: NSSize)] = labels.prefix(2).map { label in
        let s = NSAttributedString(string: label, attributes: [.font: caption, .foregroundColor: NSColor(white: 1, alpha: 0.95)])
        return (s, s.size())
    }
    static let lightLabels: [(text: NSAttributedString, size: NSSize)] = labels.prefix(2).map { label in
        let s = NSAttributedString(string: label, attributes: [.font: caption, .foregroundColor: NSColor(white: 0, alpha: 0.85)])
        return (s, s.size())
    }

    init(_ options: Options) {
        self.options = options
        scheme = FileScheme(options)
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        item.autosaveName = "usage"
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.wantsLayer = true
        item.button?.layer?.addSublayer(meterLayer)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        toneWatch = item.button?.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.draw() }
        }
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(self, selector: #selector(screensDidSleep), name: NSWorkspace.screensDidSleepNotification, object: nil)
        ws.addObserver(self, selector: #selector(screensDidWake), name: NSWorkspace.screensDidWakeNotification, object: nil)
        tick()
        startTimer(interval: 3.0)
    }

    func startTimer(interval: TimeInterval? = nil) {
        guard !screensSleeping else { return }
        let wanted = interval ?? (panelOpen ? 1.0 : 3.0)
        if timer != nil, timerInterval == wanted { return }
        timer?.invalidate()
        let t = Timer.scheduledTimer(withTimeInterval: wanted, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = wanted * 0.25
        timer = t
        timerInterval = wanted
    }

    func stopTimer() {
        timer?.invalidate()
        timer = nil
        timerInterval = 0
    }

    @objc func screensDidSleep() {
        screensSleeping = true
        stopTimer()
    }

    @objc func screensDidWake() {
        screensSleeping = false
        tick()
        startTimer()
    }

    var panelOpen: Bool { panel?.isVisible == true }

    func tick() {
        let cpu = sampler.cpu()
        values = [cpu, sampler.memory()]
        let point: [Any] = [cpu ?? NSNull(), sampler.gpu() ?? NSNull()] + sampler.io()
        let nowMs = (Date().timeIntervalSince1970 * 1000).rounded()
        while trail.count > 1, let first = trail.first?["t"] as? Double, nowMs - first > 61_500 {
            trail.removeFirst()
        }
        if trail.count >= 60 { trail.removeFirst(trail.count - 59) }
        trail.append(["t": nowMs, "values": point])
        draw()
        if panelOpen, Date() >= nextProcessSample { sampleProcesses() }
    }

    func sampleProcesses() {
        guard !sampling else { return }
        sampling = true
        nextProcessSample = Date().addingTimeInterval(0.9)
        var apps: [Int32: RunningApp] = [:]
        for app in NSWorkspace.shared.runningApplications {
            apps[app.processIdentifier] = RunningApp(name: app.localizedName ?? "", bundle: app.bundleURL?.path,
                                                     regular: app.activationPolicy == .regular)
        }
        let open = panelOpen
        let loadID = panelLoadID
        let trail = self.trail
        queue.async { [weak self] in
            guard let self else { return }
            let data = self.processes.sample(apps: apps, open: open, trail: trail)
            let json = (try? JSONSerialization.data(withJSONObject: data)).map { String(decoding: $0, as: UTF8.self) }
            DispatchQueue.main.async {
                self.sampling = false
                guard loadID == self.panelLoadID else {
                    if self.panelOpen {
                        self.nextProcessSample = .distantPast
                        self.sampleProcesses()
                    }
                    return
                }
                guard let json else { return }
                if self.panelReady {
                    self.pendingSampleJSON = nil
                    self.panelView?.evaluateJavaScript("window.usageSample?.(\(json))")
                } else if self.panelOpen {
                    self.pendingSampleJSON = json
                }
            }
        }
    }

    func draw() {
        let dark = item.button?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let ints = values.map { $0.map { Int($0.rounded()) } }
        let sig = BarSignature(cpu: ints[0], mem: ints[1], isDark: dark)
        guard let button = item.button, sig != lastBar else { return }
        lastBar = sig
        let tones = dark ? Self.darkColors : Self.lightColors
        let ink = NSColor(white: dark ? 1 : 0, alpha: 1)
        let primary = ink.withAlphaComponent(dark ? 0.95 : 0.85)
        let track = ink.withAlphaComponent(dark ? 0.22 : 0.15)
        let cachedLabels = dark ? Self.darkLabels : Self.lightLabels
        let meters = values.indices.map { index -> (name: NSAttributedString, nameWidth: CGFloat, value: NSAttributedString, valueWidth: CGFloat, fraction: Double, tone: NSColor) in
            let valStr = NSAttributedString(string: ints[index].map(String.init) ?? "–",
                                            attributes: [.font: Self.digits, .foregroundColor: primary])
            return (name: cachedLabels[index].text,
                    nameWidth: cachedLabels[index].size.width,
                    value: valStr,
                    valueWidth: valStr.size().width,
                    fraction: min(max(Double(ints[index] ?? 0) / 100, 0), 1),
                    tone: tones[index])
        }
        let ring: CGFloat = 18
        let column = meters.map { max($0.nameWidth, $0.valueWidth) }.max() ?? 0
        let slot = ceil(ring + 3 + column)
        let gap: CGFloat = 5
        let pad: CGFloat = 6
        let width = pad * 2 + slot * CGFloat(meters.count) + gap * CGFloat(meters.count - 1)
        let caption = Self.caption
        let digits = Self.digits
        // Assigning button.image re-runs Auto Layout for the whole status item on every change.
        let size = NSSize(width: width, height: 22)
        let scale: CGFloat = 2
        guard let context = CGContext(data: nil, width: Int(ceil(width * scale)), height: Int(size.height * scale), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.translateBy(x: 0, y: size.height * scale)
        context.scaleBy(x: scale, y: -scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        let top = 2 + digits.ascender
        let bottom = 21 + digits.descender
        for (index, meter) in meters.enumerated() {
            let left = pad + CGFloat(index) * (slot + gap)
            let center = NSPoint(x: left + ring / 2, y: 11)
            let radius = ring / 2 - 1.5
            let base = NSBezierPath()
            base.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360)
            base.lineWidth = 3
            track.setStroke()
            base.stroke()
            if meter.fraction > 0 {
                let arc = NSBezierPath()
                arc.appendArc(withCenter: center, radius: radius, startAngle: -90,
                              endAngle: -90 + 360 * meter.fraction, clockwise: false)
                arc.lineWidth = 3
                arc.lineCapStyle = .round
                meter.tone.setStroke()
                arc.stroke()
            }
            let x = left + ring + 3
            meter.name.draw(at: NSPoint(x: x, y: top - caption.ascender))
            meter.value.draw(at: NSPoint(x: x, y: bottom - digits.ascender))
        }
        NSGraphicsContext.restoreGraphicsState()
        if item.length != width { item.length = width }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        meterLayer.contentsScale = scale
        meterLayer.frame = CGRect(x: 0, y: ((button.bounds.height - size.height) / 2).rounded(), width: width, height: size.height)
        meterLayer.contents = context.makeImage()
        CATransaction.commit()
    }

    @objc func clicked() {
        clickPoint = NSEvent.mouseLocation
        if NSApp.currentEvent?.type == .rightMouseUp {
            let menu = NSMenu()
            menu.addItem(withTitle: "활성 상태 보기 열기", action: #selector(openActivityMonitor), keyEquivalent: "").target = self
            menu.addItem(withTitle: "새로고침", action: #selector(reloadPanel), keyEquivalent: "r").target = self
            menu.addItem(.separator())
            menu.addItem(withTitle: "종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            item.menu = menu
            item.button?.performClick(nil)
            item.menu = nil
            return
        }
        if panelOpen { hidePanel() } else { showPanel() }
    }

    @objc func openActivityMonitor() {
        let monitor = URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app")
        NSWorkspace.shared.openApplication(at: monitor, configuration: NSWorkspace.OpenConfiguration())
    }

    @objc func reloadPanel() {
        panelLoadID &+= 1
        panelReady = false
        pendingSampleJSON = nil
        queue.async { [weak self] in self?.processes.sentIcons.removeAll() }
        panelView?.reload()
        nextProcessSample = .distantPast
        sampleProcesses()
    }

    func makePanel() -> KeyPanel {
        panelLoadID &+= 1
        panelReady = false
        pendingSampleJSON = nil
        queue.async { [weak self] in self?.processes.sentIcons.removeAll() }
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(scheme, forURLScheme: FileScheme.name)
        config.userContentController.add(Relay { [weak self] in self?.received($0) }, name: "usage")
        if let host = options.file("usage-host.js") {
            config.userContentController.addUserScript(WKUserScript(source: String(decoding: host, as: UTF8.self),
                                                                    injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        let web = WKWebView(frame: .zero, configuration: config)
        web.setValue(false, forKey: "drawsBackground")
        web.underPageBackgroundColor = .clear
        web.load(URLRequest(url: URL(string: "\(FileScheme.name)://app/task-monitor.html")!))
        let made = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 1096, height: 496),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        made.isOpaque = false
        made.backgroundColor = .clear
        made.hasShadow = true
        made.level = .statusBar
        made.isReleasedWhenClosed = false
        made.hidesOnDeactivate = false
        made.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        made.contentView = web
        panelView = web
        return made
    }

    func showPanel() {
        panelUnloadTask?.cancel()
        panelUnloadTask = nil
        let panel = self.panel ?? makePanel()
        self.panel = panel
        let click = clickPoint ?? NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(click, $0.frame, false) }) ?? NSScreen.main else { return }
        let bounds = screen.visibleFrame
        let height = UserDefaults.standard.double(forKey: "panelHeight")
        let size = NSSize(width: min(1096, bounds.width - 16), height: min(height > 0 ? height : 496, bounds.height - 16))
        let right = min(bounds.maxX - 8, max(click.x + size.width / 2, bounds.minX + 8 + size.width))
        panel.setFrame(NSRect(x: right - size.width, y: bounds.maxY - 6 - size.height, width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()
        panel.makeKey()
        panel.invalidateShadow()
        item.button?.highlight(true)
        nextProcessSample = .distantPast
        startTimer(interval: 1.0)
        tick()
        if outsideClicks == nil {
            outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                self?.hidePanel()
            }
        }
    }

    func hidePanel() {
        panel?.orderOut(nil)
        item.button?.highlight(false)
        pendingSampleJSON = nil
        startTimer(interval: 3.0)
        if let outsideClicks { NSEvent.removeMonitor(outsideClicks) }
        outsideClicks = nil
        panelUnloadTask?.cancel()
        let task = DispatchWorkItem { [weak self] in
            guard let self, !self.panelOpen else { return }
            self.panelReady = false
            self.pendingSampleJSON = nil
            self.queue.async { [weak self] in
                self?.processes.kernelRow = nil
                self?.processes.kernel = nil
            }
            self.panelView?.configuration.userContentController.removeScriptMessageHandler(forName: "usage")
            self.panel?.contentView = nil
            self.panelView = nil
            self.panel = nil
        }
        panelUnloadTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: task)
    }

    func reply(_ body: [String: Any]) {
        guard let json = try? JSONSerialization.data(withJSONObject: body) else { return }
        panelView?.evaluateJavaScript("window.usageReply?.(\(String(decoding: json, as: UTF8.self)))")
    }

    func act(pid: Int32, birth: String, action: String) -> String? {
        guard pid > 0, pid != getpid(), let now = ProcessSampler.birth(pid), now.birth == birth else { return "process changed" }
        guard now.uid == getuid() else { return "permission denied" }
        switch action {
        case "close":
            guard let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular else { return "no closable window" }
            return app.terminate() ? nil : "no closable window"
        case "terminate", "kill":
            guard kill(pid, action == "kill" ? SIGKILL : SIGTERM) == 0 else { return errno == EPERM ? "permission denied" : "process changed" }
            return nil
        default:
            return "unsupported action"
        }
    }

    func received(_ message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        switch type {
        case "ready":
            panelReady = true
            if let json = pendingSampleJSON {
                pendingSampleJSON = nil
                panelView?.evaluateJavaScript("window.usageSample?.(\(json))")
            } else if !sampling {
                nextProcessSample = .distantPast
                sampleProcesses()
            }
        case "close":
            hidePanel()
        case "height":
            guard let panel, let value = (body["value"] as? NSNumber)?.doubleValue, value > 100 else { return }
            UserDefaults.standard.set(value, forKey: "panelHeight")
            let screen = panel.screen ?? NSScreen.main
            let height = min(CGFloat(value), (screen?.visibleFrame.height ?? CGFloat(value)) - 16)
            var frame = panel.frame
            frame.origin.y = frame.maxY - height
            frame.size.height = height
            panel.setFrame(frame, display: true)
            panel.invalidateShadow()
        case "action":
            let request = body["request"] as? String ?? ""
            let action = body["action"] as? String ?? ""
            let targets: [[String: Any]] = (body["targets"] as? [[String: Any]]) ?? [body]
            var count = 0
            var failure: String?
            for target in targets {
                let pid = Int32((target["pid"] as? NSNumber)?.intValue ?? 0)
                let birth = target["birth"] as? String ?? ""
                if let error = act(pid: pid, birth: birth, action: action) { failure = failure ?? error } else { count += 1 }
            }
            if count > 0 {
                reply(["request": request, "ok": true, "count": count])
            } else {
                reply(["request": request, "ok": false, "error": failure ?? "process changed"])
            }
            nextProcessSample = Date().addingTimeInterval(0.3)
        default:
            break
        }
    }
}

UserDefaults.standard.register(defaults: ["NSStatusItem Preferred Position usage": 300])
let app = NSApplication.shared
let controller = Controller(Options(CommandLine.arguments))
app.delegate = controller
app.setActivationPolicy(.accessory)
app.run()
