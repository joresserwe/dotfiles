import AppKit
import IOKit
import os

let primaryName = "RustDesk 16x9"
let secondaryName = "RustDesk 16x9 B"
let helper = "/Library/PrivilegedHelperTools/com.dotfiles.rustdesk-lid"
let appID = "app.simpledisplay"
let preferences = UserDefaults(suiteName: appID)!
let displayState = UserDefaults(suiteName: "com.dotfiles.rustdesk-displays")!
let priorKey = "localMainUUID"
let releaseDelay: TimeInterval = 300

func run(_ path: String, _ arguments: [String]) throws -> String {
    let process = Process()
    let output = Pipe()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.standardOutput = output
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw DisplayError.command(path) }
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

enum DisplayError: Error { case command(String), configuration, sessionUnknown }

func connected() throws -> Bool {
    switch try run(helper, ["status"]) {
    case "connected": return true
    case "disconnected": return false
    default: throw DisplayError.sessionUnknown
    }
}

func request(_ action: String, _ items: [URLQueryItem]) throws {
    var url = URLComponents()
    url.scheme = "simpledisplay"
    url.host = action
    url.queryItems = items
    let screens = (try? activeDisplays())?.map { "\($0):\(CGDisplaySerialNumber($0))" } ?? []
    Logger(subsystem: "com.dotfiles.rustdesk-displays", category: "request")
        .notice("\(url.url!.absoluteString, privacy: .public) active=\(screens, privacy: .public)")
    _ = try run("/usr/bin/open", ["-g", "-b", appID, url.url!.absoluteString])
}

func byName(_ name: String) -> [URLQueryItem] { [URLQueryItem(name: "name", value: name)] }

func rememberMode(_ mode: CGDisplayMode, for name: String, state: UserDefaults) {
    let settings = ["width": String(mode.width), "height": String(mode.height),
                    "refresh": String(mode.refreshRate > 0 ? mode.refreshRate : 60),
                    "hidpi": String(mode.pixelWidth == 2 * mode.width)]
    state.set(settings, forKey: "lastMode." + name)
}

func creationSettings(_ name: String, state: UserDefaults) -> [String: String] {
    state.dictionary(forKey: "lastMode." + name) as? [String: String] ??
        ["width": "1920", "height": "1080", "refresh": "60", "hidpi": "true"]
}

func create(_ name: String, state: UserDefaults = displayState) throws {
    let settings = creationSettings(name, state: state)
    try request("create", byName(name) + settings.map { URLQueryItem(name: $0.key, value: $0.value) })
}

func activeDisplays() throws -> [CGDirectDisplayID] {
    var count: UInt32 = 0
    guard CGGetActiveDisplayList(0, nil, &count) == .success else { throw DisplayError.configuration }
    if count == 0 { return [] }
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
    guard CGGetActiveDisplayList(count, &ids, &count) == .success else { throw DisplayError.configuration }
    return Array(ids.prefix(Int(count)))
}

func uuid(_ id: CGDirectDisplayID) -> String? {
    CGDisplayCreateUUIDFromDisplayID(id).map {
        CFUUIDCreateString(nil, $0.takeRetainedValue()) as String
    }
}

func setMain(_ target: CGDirectDisplayID, screens: [CGDirectDisplayID]) throws {
    guard target != CGMainDisplayID() else { return }
    let origin = CGDisplayBounds(target).origin
    var config: CGDisplayConfigRef?
    guard CGBeginDisplayConfiguration(&config) == .success else { throw DisplayError.configuration }
    for screen in screens {
        let point = CGDisplayBounds(screen).origin
        guard CGConfigureDisplayOrigin(config, screen, Int32(point.x - origin.x),
                                       Int32(point.y - origin.y)) == .success else {
            CGCancelDisplayConfiguration(config)
            throw DisplayError.configuration
        }
    }
    guard CGCompleteDisplayConfiguration(config, .forSession) == .success else { throw DisplayError.configuration }
}

func lidClosed() -> Bool {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
    guard service != 0 else { return false }
    defer { IOObjectRelease(service) }
    return IORegistryEntryCreateCFProperty(service, "AppleClamshellState" as CFString,
                                           kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool == true
}

struct Profile: Decodable {
    let name: String
    let vendorID: UInt32
    let productID: UInt32
    let serial: UInt32?

    func matches(_ id: CGDirectDisplayID) -> Bool {
        CGDisplayVendorNumber(id) == vendorID && CGDisplayModelNumber(id) == productID &&
            serial == CGDisplaySerialNumber(id)
    }
}
struct SavedDisplay: Decodable {
    let name: String?
    let isDisabled: Bool
    let lastKnownID: CGDirectDisplayID?
}

func saved<T: Decodable>(_ key: String, as type: [T].Type) throws -> [T] {
    guard let data = preferences.data(forKey: "com.simpledisplay." + key) else { return [] }
    return try JSONDecoder().decode(type, from: data)
}

func toggleSecondary(_ name: String, session: () throws -> Bool) throws {
    guard try session() else { print("Connect a RustDesk desktop session first."); return }
    func active() throws -> Bool {
        guard let profile = try saved("virtualDisplays", as: [Profile].self).first(where: { $0.name == name }) else { return false }
        return try activeDisplays().contains(where: profile.matches)
    }
    let enable = try !active()
    // SimpleDisplay ignores URL commands while a previous display change settles.
    for _ in 0..<5 {
        guard try session() else { return }
        let exists = try saved("virtualDisplays", as: [Profile].self).contains { $0.name == name }
        if enable && !exists { try create(name) }
        else { try request(enable ? "enable" : "disable", byName(name)) }
        for _ in 0..<10 {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15))
            if try active() == enable {
                print(enable ? "Second display on" : "Second display off")
                return
            }
        }
    }
    throw DisplayError.configuration
}

func releaseAction(active: Bool, screenCount: Int, uninstalling: Bool) -> String? {
    // SimpleDisplay needs another active display to take over before it can disable the last one.
    if uninstalling || (active && screenCount == 1) { return "remove" }
    return active ? "disable" : nil
}

@discardableResult
func reconcile(_ remote: Bool, primary: String = primaryName,
               secondary: String = secondaryName, state: UserDefaults = displayState,
               uninstalling: Bool = false) throws -> Bool {
    let screens = try activeDisplays()
    let profiles = try saved("virtualDisplays", as: [Profile].self)
    let mainProfile = profiles.first { $0.name == primary }
    let extraProfile = profiles.first { $0.name == secondary }
    let main = mainProfile.flatMap { screens.first(where: $0.matches) }
    let extra = extraProfile.flatMap { screens.first(where: $0.matches) }
    let local = screens.filter { $0 != main && $0 != extra }
    let current = CGMainDisplayID()
    if remote {
        if NSRunningApplication.runningApplications(withBundleIdentifier: appID).isEmpty {
            _ = try run("/usr/bin/open", ["-g", "-a", "SimpleDisplay"])
            return true
        }
        if local.contains(current), state.string(forKey: priorKey) == nil {
            state.set(uuid(current), forKey: priorKey)
        }
        if let main {
            try setMain(main, screens: screens)
            return false
        }
        if mainProfile != nil { try request("enable", byName(primary)) }
        else { try create(primary, state: state) }
        return true
    }

    let closed = lidClosed()
    if !closed && !local.contains(where: { CGDisplayIsBuiltin($0) != 0 }) {
        let disabled = try saved("displayState", as: [SavedDisplay].self)
        if let id = disabled.first(where: {
            $0.isDisabled && $0.lastKnownID.map { CGDisplayIsBuiltin($0) != 0 } == true
        })?.lastKnownID {
            try request("enable", [URLQueryItem(name: "id", value: String(id))])
            return true
        }
    }
    guard closed || !local.isEmpty else { return true }
    if (current == main || current == extra),
       let target = local.first(where: { uuid($0) == state.string(forKey: priorKey) })
            ?? local.first(where: { CGDisplayIsBuiltin($0) != 0 }) ?? local.first {
        try setMain(target, screens: screens)
    }
    // SimpleDisplay changes displays asynchronously. Let each topology change settle.
    for (profile, id) in [(extraProfile, extra), (mainProfile, main)] {
        if let profile, let action = releaseAction(active: id != nil, screenCount: screens.count,
                                                   uninstalling: uninstalling) {
            if action == "remove", !uninstalling, let id {
                guard let mode = CGDisplayCopyDisplayMode(id) else { throw DisplayError.configuration }
                rememberMode(mode, for: profile.name, state: state)
            }
            try request(action, byName(profile.name))
            return true
        }
    }
    state.removeObject(forKey: priorKey)
    if uninstalling {
        for name in [primary, secondary] { state.removeObject(forKey: "lastMode." + name) }
    }
    return false
}

func consoleUser() throws -> Bool {
    let owner = try FileManager.default.attributesOfItem(atPath: "/dev/console")[.ownerAccountID] as? NSNumber
    return owner?.uint32Value == getuid()
}

func localNeedsReconcile(closed: Bool) -> Bool {
    if displayState.string(forKey: priorKey) != nil { return true }
    guard !closed, let entries = try? saved("displayState", as: [SavedDisplay].self) else { return false }
    return entries.contains {
        $0.isDisabled && $0.name != primaryName && $0.name != secondaryName &&
            ($0.lastKnownID.map { CGDisplayIsBuiltin($0) != 0 } == true || $0.name?.hasPrefix("Built-in") == true)
    }
}

func watch() throws {
    var pending: DispatchWorkItem?
    var releaseAt: Date?
    var wasRemote = false
    var settledLocal = false
    var lastLidClosed = lidClosed()
    func schedule(_ delay: Double, force: Bool = false) {
        if force { settledLocal = false }
        pending?.cancel()
        let item = DispatchWorkItem {
            do {
                guard try consoleUser() else { settledLocal = false; return }
                let remote = try connected()
                let closed = lidClosed()
                if closed != lastLidClosed {
                    lastLidClosed = closed
                    settledLocal = false
                }
                if remote {
                    wasRemote = true
                    settledLocal = false
                    releaseAt = nil
                } else if wasRemote && closed {
                    let deadline = releaseAt ?? Date(timeIntervalSinceNow: releaseDelay)
                    releaseAt = deadline
                    if deadline.timeIntervalSinceNow > 0 { schedule(deadline.timeIntervalSinceNow); return }
                } else if !wasRemote && settledLocal && !localNeedsReconcile(closed: closed) {
                    return
                }
                // After a screen lock moves the session off the console, this process stops
                // receiving display changes and its display list goes stale, so each pass runs
                // in a fresh process.
                if try run(CommandLine.arguments[0], ["reconcile", remote ? "remote" : "local"]) == "pending" {
                    settledLocal = false
                    schedule(2)
                } else if !remote {
                    wasRemote = false
                    releaseAt = nil
                    settledLocal = true
                }
            } catch {
                settledLocal = false
                NSLog("RustDesk displays: %@", String(describing: error))
            }
        }
        pending = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    let observer = Process()
    let events = Pipe()
    observer.executableURL = URL(fileURLWithPath: helper)
    observer.arguments = ["observe"]
    observer.standardOutput = events
    events.fileHandleForReading.readabilityHandler = { handle in
        if handle.availableData.isEmpty { handle.readabilityHandler = nil; return }
        DispatchQueue.main.async { schedule(0, force: true) }
    }
    observer.terminationHandler = { _ in exit(1) }
    try observer.run()
    signal(SIGTERM, SIG_IGN)
    let stop = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    stop.setEventHandler {
        observer.terminationHandler = nil
        if observer.isRunning { observer.terminate(); observer.waitUntilExit() }
        exit(0)
    }
    stop.resume()
    let center = NSWorkspace.shared.notificationCenter
    let wake = center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
        schedule(1, force: true)
    }
    let timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in schedule(0) }
    timer.tolerance = 10
    withExtendedLifetime((observer, events, wake, timer, stop)) { RunLoop.main.run() }
}

#if !DISPLAY_TEST
do {
    switch Array(CommandLine.arguments.dropFirst()) {
    case []: try watch()
    case ["reconcile", "remote"], ["reconcile", "local"]:
        print(try reconcile(CommandLine.arguments[2] == "remote") ? "pending" : "done")
    case ["toggle-secondary"]:
        if try consoleUser() { try toggleSecondary(secondaryName, session: connected) }
    case ["cleanup"]:
        if try consoleUser() {
            for _ in 0..<8 {
                if try !reconcile(false, uninstalling: true) { exit(0) }
                Thread.sleep(forTimeInterval: 1)
            }
            exit(1)
        }
    default: exit(2)
    }
} catch {
    FileHandle.standardError.write(Data("RustDesk displays: \(error)\n".utf8))
    exit(1)
}
#endif
