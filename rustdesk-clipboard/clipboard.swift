import AppKit
import Compression
import Foundation
import UniformTypeIdentifiers

// RustDesk writes remote clipboard payloads as two NSPasteboardItems:
// item 0 holds only dyn.com.rustdesk.owner and item 1 holds the actual data.
// AppleScript (osascript, used by agy/claude for image paste) only inspects
// item 0, so it sees an empty clipboard. Merging both into one item preserves
// the owner marker (preventing RustDesk sync loops) while making item 0 readable.
private let ownerType = NSPasteboard.PasteboardType("dyn.com.rustdesk.owner")

@discardableResult
private func mergeRustDeskItems(_ items: [NSPasteboardItem], on pasteboard: NSPasteboard, count: Int) -> Bool {
    guard items.count == 2 else { return false }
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

    let merged = NSPasteboardItem()
    for (type, data) in payload {
        merged.setData(data, forType: type)
    }
    merged.setData(ownerData, forType: ownerType)

    guard pasteboard.changeCount == count else { return false }
    pasteboard.clearContents()
    return pasteboard.writeObjects([merged])
}

// Notes' file URL can be denied even though the original photo is embedded in the RTFD.
private func notesImage(_ item: NSPasteboardItem) -> Data? {
    guard let data = item.data(forType: .rtfd),
          let text = NSAttributedString(rtfd: data, documentAttributes: nil),
          text.string.trimmingCharacters(in: .whitespacesAndNewlines) == "\u{fffc}" else { return nil }
    let index = (text.string as NSString).range(of: "\u{fffc}").location
    guard let attachment = text.attribute(.attachment, at: index, effectiveRange: nil) as? NSTextAttachment,
          let file = attachment.fileWrapper, file.isRegularFile else { return nil }
    return file.regularFileContents
}

// Universal Clipboard may only offer a file in useractivityd's protected container.
// Reading it from a process started by kitty fails with "Operation not permitted".
private let photoPort = "com.dotfiles.rustdesk-clipboard.photo" as CFString
private let sharedItems = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
    "Library/Group Containers/group.com.apple.coreservices.useractivityd/shared-pasteboard/items")

func sharedPhoto(_ path: String, root: URL = sharedItems) -> Data? {
    let url = URL(fileURLWithPath: path)
    let folder = url.deletingLastPathComponent()
    guard UUID(uuidString: folder.lastPathComponent) != nil,
          folder.deletingLastPathComponent().path == root.path,
          url.resolvingSymlinksInPath().path == url.path,
          UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true,
          (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return nil }
    return try? Data(contentsOf: url)
}

private func requestSharedPhoto(_ url: URL) -> Data? {
    guard let port = CFMessagePortCreateRemote(nil, photoPort) else { return nil }
    var reply: Unmanaged<CFData>?
    guard CFMessagePortSendRequest(port, 0, Data(url.path.utf8) as CFData, 1, 30,
                                   CFRunLoopMode.defaultMode.rawValue, &reply) == kCFMessagePortSuccess,
          let data = reply?.takeRetainedValue() as Data?, !data.isEmpty else { return nil }
    return data
}

private func phoneImage(_ pasteboard: NSPasteboard) -> Data? {
    guard let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
          urls.count == 1, let url = urls.first, url.isFileURL, (url.host ?? "").isEmpty,
          UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true,
          let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isAliasFileKey]),
          info.isRegularFile == true, info.isSymbolicLink == false, info.isAliasFile == false else { return nil }
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    return (try? Data(contentsOf: url)) ?? requestSharedPhoto(url)
}

private func imageSize(_ source: CGImageSource) -> (width: Int, height: Int)? {
    guard let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = info[kCGImagePropertyPixelWidth] as? Int, width > 0,
          let height = info[kCGImagePropertyPixelHeight] as? Int, height > 0 else { return nil }
    return (width, height)
}

private func orientedImage(_ source: CGImageSource, maxSize: Int) -> CGImage? {
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maxSize,
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
}

private func imagePNG(_ bytes: Data) -> Data? {
    guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
          let type = CGImageSourceGetType(source) as String?, UTType(type)?.conforms(to: .image) == true,
          let size = imageSize(source),
          let image = orientedImage(source, maxSize: max(size.width, size.height)) else { return nil }
    return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
}

@discardableResult
func normalizePasteboard(_ pasteboard: NSPasteboard, expectedChangeCount: Int) -> Bool {
    guard pasteboard.changeCount == expectedChangeCount, let items = pasteboard.pasteboardItems else { return false }
    guard items.count == 1, let item = items.first else {
        return mergeRustDeskItems(items, on: pasteboard, count: expectedChangeCount)
    }
    let types = item.types
    guard !types.contains(.png), !types.contains(.tiff), !types.contains(ownerType) else { return false }
    let bytes: Data?
    if types.contains(.init("com.apple.notes.richtext")), types.contains(.rtfd) {
        bytes = notesImage(item)
    } else if types.contains(.init("com.apple.is-remote-clipboard")),
              types.contains(.init("com.apple.mobileslideshow.asset.localidentifier")), types.contains(.fileURL) {
        bytes = phoneImage(pasteboard)
    } else {
        return false
    }
    guard let bytes, pasteboard.changeCount == expectedChangeCount, let png = imagePNG(bytes) else { return false }
    let original = NSPasteboardItem()
    let enriched = NSPasteboardItem()
    guard enriched.setData(png, forType: .png) else { return false }
    for type in types {
        guard let data = item.data(forType: type), original.setData(data, forType: type),
              enriched.setData(data, forType: type) else { return false }
    }
    guard pasteboard.changeCount == expectedChangeCount else { return false }
    let count = pasteboard.prepareForNewContents(with: .currentHostOnly)
    if pasteboard.writeObjects([enriched]) { return true }
    if pasteboard.changeCount == count { pasteboard.writeObjects([original]) }
    return false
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
    let maxSize = max(1, Int(Double(max(width, height)) * scale))
    guard let image = orientedImage(source, maxSize: maxSize) else { return nil }
    return NSBitmapImageRep(cgImage: image).tiffRepresentation
}

@discardableResult
func processChange(_ pasteboard: NSPasteboard, count: Int, windowsClipboard: Bool) -> Bool {
    guard let items = pasteboard.pasteboardItems else { return false }
    guard windowsClipboard, items.count == 1 else {
        return mergeRustDeskItems(items, on: pasteboard, count: count)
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
          let (width, height) = imageSize(source) else { return false }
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
    let ready = autoreleasepool {
        let pasteboard = NSPasteboard.general
        let count = pasteboard.changeCount
        return normalizePasteboard(pasteboard, expectedChangeCount: count) || pasteboard.changeCount == count
    }
    exit(ready ? 0 : 1)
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

let photoServer = CFMessagePortCreateLocal(nil, photoPort, { _, _, request, _ in
    guard let request, let path = String(data: request as Data, encoding: .utf8),
          let photo = sharedPhoto(path) else { return nil }
    return Unmanaged.passRetained(photo as CFData)
}, nil, nil)
if let photoServer {
    CFRunLoopAddSource(CFRunLoopGetMain(), CFMessagePortCreateRunLoopSource(nil, photoServer, 0), .commonModes)
} else {
    fputs("rustdesk-clipboard: photo port unavailable\n", stderr)
}

withExtendedLifetime((timer, observers, photoServer)) {
    RunLoop.main.run()
}
#endif
