import AppKit
import Compression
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

// RustDesk 1.5.5 sends TIFF (decoded as RGBA) and PNG in one message.
// The peer timed out after 11.6 MB. On Windows the RGBA path alone
// supplies both a bitmap and an encoded PNG.
private let transferBytes = 2 * 1024 * 1024
private let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

// addTypes returns -1 for another app's pasteboard. Publish a promised TIFF
// before decoding, so RustDesk cannot start reading the originals during conversion.
private final class ImageProvider: NSObject, NSPasteboardItemDataProvider {
    let render: () -> Data?

    init(_ render: @escaping () -> Data?) {
        self.render = render
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        if let data = render() { item.setData(data, forType: type) }
    }
}

private func transferTIFF(_ source: CGImageSource, width: Int, height: Int) -> Data? {
    let pixels = Double(width) * Double(height)
    var scale = min(1, sqrt(Double(transferBytes) / (4 * pixels)))
    // RustDesk compresses RGBA with zstd. LZ4 gives a cheap estimate for
    // text-heavy screenshots, where shrinking to the raw byte limit loses detail.
    if scale < 1, pixels <= 16_777_216,
       let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
       let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) {
        var buffer = [UInt8](repeating: 0, count: transferBytes)
        if compression_encode_buffer(&buffer, transferBytes, bytes, CFDataGetLength(data),
                                     nil, COMPRESSION_LZ4_RAW) > 0 {
            scale = 1
        }
    }
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: max(1, Int(Double(max(width, height)) * scale)),
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
    return NSBitmapImageRep(cgImage: image).tiffRepresentation
}

@discardableResult
func processChange(_ pasteboard: NSPasteboard, count: Int, windowsClipboard: Bool) -> Bool {
    guard windowsClipboard, let items = pasteboard.pasteboardItems, items.count == 1 else {
        return normalizePasteboard(pasteboard, expectedChangeCount: count)
    }
    let item = items[0]
    guard !item.types.isEmpty, item.types.allSatisfy({ $0 == .png || $0 == .tiff }),
          pasteboard.changeCount == count else { return false }
    let original = NSPasteboardItem()
    for type in item.types {
        guard let data = item.data(forType: type), original.setData(data, forType: type) else { return false }
    }
    let pngBytes = original.data(forType: .png)?.count ?? 0
    guard let data = original.data(forType: .tiff) ?? original.data(forType: .png),
          let source = CGImageSourceCreateWithData(data as CFData, nil),
          let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = info[kCGImagePropertyPixelWidth] as? Int, width > 0,
          let height = info[kCGImagePropertyPixelHeight] as? Int, height > 0 else { return false }
    let rgbaBytes = item.types.contains(.tiff) ? 4 * Double(width) * Double(height) : 0
    guard rgbaBytes + Double(pngBytes) > Double(transferBytes) else { return false }

    let provider = ImageProvider { transferTIFF(source, width: width, height: height) }
    let transfer = NSPasteboardItem()
    guard original.setData(Data([2]), forType: ownerType),
          transfer.setDataProvider(provider, forTypes: [.tiff]),
          transfer.setData(Data(), forType: transientType),
          pasteboard.changeCount == count else { return false }
    let sent = pasteboard.prepareForNewContents(with: .currentHostOnly)
    guard pasteboard.writeObjects([transfer]) else {
        if pasteboard.changeCount == sent { pasteboard.writeObjects([original]) }
        return false
    }
    // clipboard-master polls every 500 ms on macOS. Restoring the owner
    // marker prevents the original from being sent on the following poll.
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(800)) { [provider] in
        withExtendedLifetime(provider) {
            guard pasteboard.changeCount == sent else { return }
            pasteboard.prepareForNewContents(with: .currentHostOnly)
            pasteboard.writeObjects([original])
        }
    }
    return true
}

func pollPasteboard(_ pasteboard: NSPasteboard, lastChangeCount: inout Int, windowsClipboard: Bool) {
    let current = pasteboard.changeCount
    guard current != lastChangeCount else { return }
    let forward = windowsClipboard && lastChangeCount >= 0
    // prepareForNewContents increments changeCount, but the subsequent writeObjects does not.
    if forward && pasteboard.types?.isEmpty != false { return }
    lastChangeCount = current
    processChange(pasteboard, count: current, windowsClipboard: forward)
}

func connectedWindowsPeer(_ log: String) -> String? {
    guard let start = log.range(of: "Start client clipboard loop", options: .backwards),
          !log[start.upperBound...].contains("Stop client clipboard loop"),
          let info = log[..<start.lowerBound].range(of: "handle_peer_info :PeerInfo", options: .backwards),
          log[info.upperBound...].prefix(while: { !$0.isNewline }).contains("platform: \"Windows\""),
          let session = log[..<info.lowerBound].range(of: "] Session ", options: .backwards) else { return nil }
    let id = log[session.upperBound...].prefix(while: { $0.isNumber })
    guard !id.isEmpty, !log[start.upperBound...].contains("Exit io_loop of id=\(id)") else { return nil }
    return String(id)
}

#if !CLIPBOARD_TEST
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
private let home = FileManager.default.homeDirectoryForCurrentUser
private let clientLog = home.appendingPathComponent("Library/Logs/RustDesk/RustDesk_rCURRENT.log")
var lastChangeCount = -1
var screensAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
var timerRunning = false
var windowsClipboard = false
var nextSessionCheck: DispatchTime = .now()

func rustdeskRunning() -> Bool {
    NSRunningApplication.runningApplications(withBundleIdentifier: rustdeskBundleID)
        .contains { !$0.isTerminated }
}

func checkSession() {
    let gui = NSRunningApplication.runningApplications(withBundleIdentifier: rustdeskBundleID)
        .contains { !$0.isTerminated && $0.activationPolicy == .regular }
    var enabled = false
    if gui, let log = try? String(contentsOf: clientLog, encoding: .utf8),
       let id = connectedWindowsPeer(log) {
        let config = home.appendingPathComponent("Library/Preferences/com.carriez.RustDesk/peers/\(id).toml")
        enabled = (try? String(contentsOf: config, encoding: .utf8))?
            .split(separator: "\n").contains("disable_clipboard = false") == true
    }
    nextSessionCheck = .now() + .seconds(1)
    if enabled != windowsClipboard {
        windowsClipboard = enabled
        schedulePoll()
    }
}

func poll() {
    autoreleasepool {
        if DispatchTime.now() >= nextSessionCheck { checkSession() }
        pollPasteboard(.general, lastChangeCount: &lastChangeCount, windowsClipboard: windowsClipboard)
    }
}

let timer = DispatchSource.makeTimerSource(queue: .main)
timer.setEventHandler(handler: poll)

func schedulePoll() {
    let interval = DispatchTimeInterval.milliseconds(windowsClipboard ? 12 : 250)
    timer.schedule(deadline: .now() + interval, repeating: interval,
                   leeway: .milliseconds(windowsClipboard ? 2 : 50))
}

func updateTimer(immediatePoll: Bool = false) {
    if rustdeskRunning() && !screensAsleep {
        if !timerRunning {
            lastChangeCount = -1
            nextSessionCheck = .now()
            poll()
            schedulePoll()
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
#endif
