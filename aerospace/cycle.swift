import AppKit
import ApplicationServices

// AX does not publicly expose the WindowServer ID used by AeroSpace.
@_silgen_name("_AXUIElementGetWindow")
func axWindowID(_ window: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

func windowID(_ window: AXUIElement) -> CGWindowID? {
    var id: CGWindowID = 0
    return axWindowID(window, &id) == .success ? id : nil
}

func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success ? value : nil
}

func focusedID() -> CGWindowID? {
    guard let app = NSWorkspace.shared.frontmostApplication,
          let window = attribute(AXUIElementCreateApplication(app.processIdentifier), kAXFocusedWindowAttribute)
    else { return nil }
    var focused = window as! AXUIElement
    while attribute(focused, kAXRoleAttribute) as? String == kAXSheetRole,
          let parent = attribute(focused, kAXParentAttribute) {
        focused = parent as! AXUIElement
    }
    return windowID(focused)
}

func aerospace(_ args: String...) -> String? {
    let process = Process()
    let output = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["aerospace"] + args
    process.standardOutput = output
    guard (try? process.run()) != nil else { return nil }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) : nil
}

struct FocusableWindow {
    let id: CGWindowID
    let app: NSRunningApplication
    let window: AXUIElement

    func focus() -> Bool {
        guard app.activate(options: []) else { return false }
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        for _ in 0..<6 {
            if focusedID() == id { return true }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        return false
    }
}

func extraWindows(excluding managed: Set<CGWindowID>) -> [FocusableWindow] {
    guard let monitor = aerospace("list-monitors", "--focused", "--format", "%{monitor-appkit-nsscreen-screens-id}"),
          let index = Int(monitor), index > 0,
          let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
    else { return [] }
    let screens = NSScreen.screens.compactMap { screen -> CGRect? in
        guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return nil }
        return CGDisplayBounds(id)
    }
    guard screens.indices.contains(index - 1) else { return [] }
    var visible: [pid_t: Set<CGWindowID>] = [:]
    for row in windows {
        guard let id = row[kCGWindowNumber as String] as? CGWindowID, !managed.contains(id),
              let pid = row[kCGWindowOwnerPID as String] as? pid_t,
              let bounds = row[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: bounds),
              let alpha = row[kCGWindowAlpha as String] as? Double, alpha > 0,
              let layer = row[kCGWindowLayer as String] as? Int,
              (0...Int(CGWindowLevelForKey(.utilityWindow))).contains(layer) else { continue }
        let areas = screens.map { rect.intersection($0) }.map { $0.width * $0.height }
        guard areas[index - 1] > 0, areas.firstIndex(of: areas.max() ?? 0) == index - 1 else { continue }
        visible[pid, default: []].insert(id)
    }
    var result: [FocusableWindow] = []
    for (pid, ids) in visible {
        guard let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy != .prohibited else { continue }
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, 0.1)
        guard let windows = attribute(element, kAXWindowsAttribute) as? [AXUIElement] else { continue }
        for window in windows {
            guard let id = windowID(window), ids.contains(id),
                  attribute(window, kAXRoleAttribute) as? String == kAXWindowRole,
                  attribute(window, kAXMinimizedAttribute) as? Bool != true else { continue }
            result.append(FocusableWindow(id: id, app: app, window: window))
        }
    }
    return result.sorted { $0.id < $1.id }
}

func focusManagedEdge(_ index: Int) -> Bool {
    guard aerospace("focus", "--dfs-index", String(index)) != nil,
          let row = aerospace("list-windows", "--focused", "--format", "%{window-id} %{app-pid}") else { return false }
    let fields = row.split(separator: " ")
    guard fields.count == 2, let id = CGWindowID(fields[0]), let pid = pid_t(fields[1]) else { return false }
    if focusedID() == id { return true }
    guard let app = NSRunningApplication(processIdentifier: pid),
          let windows = attribute(AXUIElementCreateApplication(pid), kAXWindowsAttribute) as? [AXUIElement],
          let window = windows.first(where: { windowID($0) == id }) else { return false }
    return FocusableWindow(id: id, app: app, window: window).focus()
}

guard let direction = CommandLine.arguments.dropFirst().first, ["prev", "next"].contains(direction) else { exit(2) }
let lock = open((NSTemporaryDirectory() as NSString).appendingPathComponent("aerospace-cycle.lock"), O_CREAT | O_RDWR, 0o600)
guard lock >= 0, flock(lock, LOCK_EX) == 0 else { exit(1) }
let relative = "dfs-" + direction
guard AXIsProcessTrusted() else { exit(aerospace("focus", "--wrap-around", relative) == nil ? 1 : 0) }
let current = focusedID()
let records = aerospace("list-windows", "--all", "--format", "%{window-id} %{workspace-is-focused}") ?? ""
var managed = Set<CGWindowID>()
var workspaceCount = 0
for line in records.split(separator: "\n") {
    let fields = line.split(separator: " ")
    guard fields.count == 2, let id = CGWindowID(fields[0]) else { continue }
    managed.insert(id)
    if fields[1] == "true" { workspaceCount += 1 }
}

if let current, managed.contains(current),
   aerospace("focus", "--boundaries-action", "fail", relative) != nil { exit(0) }

let forward = direction == "next"
let extras = extraWindows(excluding: managed)
let ordered = forward ? extras : Array(extras.reversed())
let start = ordered.firstIndex { $0.id == current }.map { $0 + 1 } ?? 0
for window in ordered.dropFirst(start) where window.focus() { exit(0) }

if workspaceCount > 0 {
    let index = forward ? 0 : workspaceCount - 1
    if focusManagedEdge(index) { exit(0) }
    exit(aerospace("focus", "--wrap-around", relative) == nil ? 1 : 0)
}
for window in ordered.prefix(start) where window.focus() { exit(0) }
