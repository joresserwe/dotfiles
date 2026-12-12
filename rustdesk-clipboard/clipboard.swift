import AppKit
import Foundation

// RustDesk writes remote clipboard payloads as two NSPasteboardItems:
// item 0 holds only dyn.com.rustdesk.owner and item 1 holds the actual data.
// AppleScript (osascript, used by agy/claude for image paste) only inspects
// item 0, so it sees an empty clipboard. Merging both into one item preserves
// the owner marker (preventing RustDesk sync loops) while making item 0 readable.
private let ownerType = NSPasteboard.PasteboardType("dyn.com.rustdesk.owner")

@discardableResult
func normalizePasteboard(_ pasteboard: NSPasteboard, expectedChangeCount: Int? = nil) -> Bool {
    guard let items = pasteboard.pasteboardItems, items.count == 2 else {
        return false
    }

    let first = items[0]
    let second = items[1]
    guard first.types == [ownerType],
          let ownerData = first.data(forType: ownerType),
          !second.types.isEmpty,
          !second.types.contains(ownerType) else {
        return false
    }

    var payload: [(NSPasteboard.PasteboardType, Data)] = []
    payload.reserveCapacity(second.types.count)
    for type in second.types {
        if let data = second.data(forType: type) {
            payload.append((type, data))
        }
    }
    guard !payload.isEmpty else {
        return false
    }

    if let expected = expectedChangeCount, pasteboard.changeCount != expected {
        return false
    }

    let merged = NSPasteboardItem()
    for (type, data) in payload {
        merged.setData(data, forType: type)
    }
    merged.setData(ownerData, forType: ownerType)

    pasteboard.clearContents()
    return pasteboard.writeObjects([merged])
}

let args = Array(CommandLine.arguments.dropFirst())
if args == ["--once"] {
    autoreleasepool {
        _ = normalizePasteboard(.general)
    }
    exit(0)
} else if !args.isEmpty {
    fputs("Usage: rustdesk-clipboard [--once]\n", stderr)
    exit(2)
}

private let rustdeskBundleID = "com.carriez.rustdesk"
var lastChangeCount = -1
var screensAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
var timerRunning = false

func rustdeskRunning() -> Bool {
    NSRunningApplication.runningApplications(withBundleIdentifier: rustdeskBundleID)
        .contains { !$0.isTerminated }
}

func poll() {
    autoreleasepool {
        let pb = NSPasteboard.general
        let current = pb.changeCount
        guard current != lastChangeCount else { return }
        lastChangeCount = current
        if normalizePasteboard(pb, expectedChangeCount: current) {
            lastChangeCount = pb.changeCount
        }
    }
}

let timer = DispatchSource.makeTimerSource(queue: .main)
timer.setEventHandler(handler: poll)

func updateTimer(immediatePoll: Bool = false) {
    if rustdeskRunning() && !screensAsleep {
        if !timerRunning {
            poll()
            timer.schedule(deadline: .now() + .milliseconds(250), repeating: .milliseconds(250), leeway: .milliseconds(50))
            timer.resume()
            timerRunning = true
        } else if immediatePoll {
            poll()
        }
    } else if timerRunning {
        timer.suspend()
        timerRunning = false
    }
}

let center = NSWorkspace.shared.notificationCenter
let observers = [
    center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { note in
        let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        guard app?.bundleIdentifier == rustdeskBundleID else { return }
        if CGDisplayIsAsleep(CGMainDisplayID()) == 0 {
            screensAsleep = false
        }
        updateTimer(immediatePoll: true)
    },
    center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { note in
        let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        if let bid = app?.bundleIdentifier, bid != rustdeskBundleID { return }
        updateTimer()
    },
    center.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { _ in
        screensAsleep = true
        updateTimer()
    },
    center.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { _ in
        screensAsleep = false
        updateTimer(immediatePoll: true)
    },
    center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
        if CGDisplayIsAsleep(CGMainDisplayID()) == 0 {
            screensAsleep = false
            updateTimer(immediatePoll: true)
        }
    },
]

updateTimer(immediatePoll: true)

withExtendedLifetime((timer, observers)) {
    RunLoop.main.run()
}
