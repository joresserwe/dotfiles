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

var lastChangeCount = -1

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

poll()

let timer = DispatchSource.makeTimerSource(queue: .main)
timer.schedule(deadline: .now() + .milliseconds(250), repeating: .milliseconds(250), leeway: .milliseconds(50))
timer.setEventHandler(handler: poll)
timer.resume()

dispatchMain()
