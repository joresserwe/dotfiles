import AppKit
import ApplicationServices

func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
    return value
}

func elementAttribute(_ element: AXUIElement, _ name: String) -> AXUIElement? {
    guard let value = attribute(element, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    return (value as! AXUIElement)
}

func find(_ root: AXUIElement, until deadline: Date, matching: (AXUIElement) -> Bool) -> AXUIElement? {
    repeat {
        var remaining = [root]
        var seen = Set<AXUIElement>()
        while let item = remaining.popLast() {
            if Date() >= deadline { return nil }
            guard seen.insert(item).inserted else { continue }
            if matching(item) { return item }
            remaining.append(contentsOf: attribute(item, "AXChildren") as? [AXUIElement] ?? [])
        }
        if Date() >= deadline { break }
        Thread.sleep(forTimeInterval: 0.05)
    } while Date() < deadline
    return nil
}

guard CommandLine.arguments.count == 3, let pid = Int32(CommandLine.arguments[1]),
      let app = NSRunningApplication(processIdentifier: pid), app.isActive else { exit(1) }
let path = CommandLine.arguments[2]
var isDirectory: ObjCBool = false
guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { exit(1) }
let target = URL(fileURLWithPath: path).standardizedFileURL
let application = AXUIElementCreateApplication(pid)
let deadline = Date().addingTimeInterval(4)
guard let window = elementAttribute(application, "AXFocusedWindow") else { exit(1) }
let panel = find(window, until: deadline) { attribute($0, "AXIdentifier") as? String == "open-panel" }
guard let panel else { exit(0) }
let row = find(panel, until: deadline) { item in
    guard let url = attribute(item, "AXURL") as? URL, url.isFileURL,
          url.standardizedFileURL.path == target.path else { return false }
    return !isDirectory.boolValue || attribute(item, "AXSelected") as? Bool == true
}
guard let row, app.isActive, elementAttribute(application, "AXFocusedWindow") == window else { exit(0) }
if isDirectory.boolValue {
    guard let button = find(panel, until: deadline, matching: {
              attribute($0, "AXIdentifier") as? String == "OKButton" &&
              attribute($0, "AXEnabled") as? Bool == true
          }) else { exit(0) }
    AXUIElementPerformAction(button, kAXPressAction as CFString)
} else {
    AXUIElementPerformAction(row, "AXOpen" as CFString)
}
