import AppKit
import ScreenCaptureKit
import notify

let sessionKeys = Array("asdfghjkl")
let windowDirections: [Character: String] = ["h": "left", "j": "down", "k": "up", "l": "right"]
let workspaceCommands = "np1234567890".flatMap { ["workspace-\($0)", "move-\($0)"] }
    + windowDirections.keys.flatMap { ["focus-\($0)", "move-\($0)"] }
let channel = "com.dotfiles.aerospace-sessions."
let statePath = NSTemporaryDirectory() + "aerospace-sessions"
let karabiner = "/Applications/Karabiner-Elements.app/Contents/Helpers/karabiner_cli"

struct Entry {
    let key: String
    let window: String?
    let name: String
}

@discardableResult
func run(_ path: String, _ arguments: [String]) -> String? {
    let process = Process()
    let output = Pipe()
    let exited = DispatchSemaphore(value: 0)
    var environment = ProcessInfo.processInfo.environment
    environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (environment["PATH"] ?? "/usr/bin:/bin")
    process.environment = environment
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    process.terminationHandler = { _ in exited.signal() }
    guard (try? process.run()) != nil else { return nil }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    exited.wait()
    guard process.terminationStatus == 0 else { return nil }
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

let aerospaceBinary = ["/opt/homebrew/bin/aerospace", "/usr/local/bin/aerospace"]
    .first { FileManager.default.isExecutableFile(atPath: $0) }

@discardableResult
func aerospace(_ arguments: String...) -> String? {
    if let aerospaceBinary { return run(aerospaceBinary, arguments) }
    return run("/usr/bin/env", ["aerospace"] + arguments)
}

func parseSnapshot(_ raw: String) -> (focused: String, listing: String) {
    if raw.hasPrefix("---") {
        let rest = String(raw.dropFirst(3)).drop { $0 == "\n" }
        return ("", String(rest))
    }
    guard let range = raw.range(of: "\n---") else { return ("", "") }
    let head = raw[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
    let tail = raw[range.upperBound...].drop { $0 == "\n" }
    return (head == "NONE" ? "" : head, String(tail))
}

func sessionName(_ title: String) -> String {
    let session = title.components(separatedBy: " - Remote Desktop")[0]
    return session.components(separatedBy: "@").last ?? session
}

func sessionEntries(_ listing: String) -> [Entry] {
    var entries = [Entry(key: "", window: nil, name: "로컬")]
    for line in listing.split(separator: "\n") {
        let fields = line.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard fields.count == 3, fields[1] == "com.carriez.rustdesk", fields[2].contains(" - Remote Desktop"),
              entries.count <= sessionKeys.count else { continue }
        entries.append(Entry(key: String(sessionKeys[entries.count - 1]), window: fields[0], name: sessionName(fields[2])))
    }
    return entries
}

func sessionWorkspace(_ name: String) {
    guard let listing = aerospace("list-windows", "--focused", "--format", "%{window-id}|%{app-bundle-id}|%{window-title}"),
          let window = sessionEntries(listing).last?.window, let key = name.last else { return }
    let move = name.hasPrefix("move-")
    if let direction = windowDirections[key] {
        if move {
            aerospace("move", "--window-id", window, direction)
        } else {
            aerospace("focus", "--boundaries", "all-monitors-outer-frame", direction)
        }
    } else if key == "n" || key == "p" {
        let config = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"] ?? NSHomeDirectory() + "/.config"
        run(config + "/.dotfiles/aerospace/workspace-cycle.sh",
            [key == "n" ? "next" : "prev", move ? "move" : "focus", window])
    } else {
        let target = key == "0" ? "10" : String(key)
        if move {
            aerospace("move-node-to-workspace", "--window-id", window, "--focus-follows-window", target)
        } else {
            aerospace("workspace", target)
        }
    }
}

func color(_ hex: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

func thumbnails(_ sources: [Int: CGWindowID], done: @escaping (Int, CGImage) -> Void) {
    SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { content, _ in
        guard let content else { return }
        for (index, id) in sources {
            guard let window = content.windows.first(where: { $0.windowID == id }),
                  window.frame.width > 0, window.frame.height > 0 else { continue }
            let factor = min(1, Board.thumb.width * 2 / window.frame.width, Board.thumb.height * 2 / window.frame.height)
            let configuration = SCStreamConfiguration()
            configuration.width = Int(window.frame.width * factor)
            configuration.height = Int(window.frame.height * factor)
            configuration.showsCursor = false
            SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window),
                                             configuration: configuration) { image, _ in
                guard let image else { return }
                DispatchQueue.main.async { done(index, image) }
            }
        }
    }
}

final class Board: NSView {
    static let thumb = NSSize(width: 320, height: 200)
    let entries: [Entry]
    let scale: CGFloat
    var selected = 0 { didSet { needsDisplay = true } }
    var thumbs: [Int: CGImage] = [:] { didSet { needsDisplay = true } }

    init(entries: [Entry], scale: CGFloat) {
        self.entries = entries
        self.scale = scale
        super.init(frame: NSRect(origin: .zero, size: Board.size(entries.count, scale)))
    }

    required init?(coder: NSCoder) { nil }

    static func size(_ count: Int, _ scale: CGFloat) -> NSSize {
        NSSize(width: (32 + CGFloat(count) * (thumb.width + 24) + CGFloat(count - 1) * 12) * scale, height: (thumb.height + 92) * scale)
    }

    override var isFlipped: Bool { true }

    func text(_ string: String, size: CGFloat, color: NSColor, in rect: NSRect, alignment: NSTextAlignment = .left) {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byTruncatingTail
        let font = NSFont.systemFont(ofSize: size * scale, weight: .semibold)
        let height = font.ascender - font.descender
        (string as NSString).draw(in: NSRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height),
                                  withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
    }

    func symbol(_ name: String, size: CGFloat, color: NSColor, in rect: NSRect) {
        let configuration = NSImage.SymbolConfiguration(pointSize: size * scale, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) else { return }
        image.draw(in: NSRect(x: rect.midX - image.size.width / 2, y: rect.midY - image.size.height / 2,
                              width: image.size.width, height: image.size.height))
    }

    override func draw(_ dirtyRect: NSRect) {
        let frame = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 14 * scale, yRadius: 14 * scale)
        color(0x18191D).setFill()
        frame.fill()
        color(0x2E3036).setStroke()
        frame.stroke()
        for (index, entry) in entries.enumerated() {
            let x = (16 + CGFloat(index) * (Board.thumb.width + 36)) * scale
            let thumb = NSRect(x: x + 12 * scale, y: 28 * scale, width: Board.thumb.width * scale, height: Board.thumb.height * scale)
            let icon = entry.window == nil ? "laptopcomputer" : "display"
            color(0x202127).setFill()
            NSBezierPath(roundedRect: thumb, xRadius: 6 * scale, yRadius: 6 * scale).fill()
            if let image = thumbs[index] {
                let factor = min(thumb.width / CGFloat(image.width), thumb.height / CGFloat(image.height))
                let size = NSSize(width: CGFloat(image.width) * factor, height: CGFloat(image.height) * factor)
                NSImage(cgImage: image, size: size).draw(
                    in: NSRect(x: thumb.midX - size.width / 2, y: thumb.midY - size.height / 2, width: size.width, height: size.height),
                    from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                    hints: [.interpolation: NSImageInterpolation.high.rawValue])
            } else {
                symbol(icon, size: 72, color: color(0x3D4049), in: thumb)
            }
            if index == selected {
                let ring = NSBezierPath(roundedRect: thumb.insetBy(dx: -3 * scale, dy: -3 * scale),
                                        xRadius: 8 * scale, yRadius: 8 * scale)
                ring.lineWidth = 2 * scale
                color(0x4F8CFF).setStroke()
                ring.stroke()
            }
            let row = NSRect(x: thumb.minX, y: thumb.maxY + 12 * scale, width: thumb.width, height: 26 * scale)
            let hint = entry.key.isEmpty ? "SPC" : entry.key.uppercased()
            let hintWidth = (entry.key.isEmpty ? 40 : 24) * scale
            symbol(icon, size: 15, color: color(0x8B90A0), in: NSRect(x: row.minX, y: row.minY, width: 24 * scale, height: row.height))
            text(entry.name, size: 15, color: color(index == selected ? 0xFFFFFF : 0xC9CCD3),
                 in: NSRect(x: row.minX + 30 * scale, y: row.minY, width: row.width - 38 * scale - hintWidth, height: row.height))
            text(hint, size: 12, color: color(0x8B90A0),
                 in: NSRect(x: row.maxX - hintWidth, y: row.minY, width: hintWidth, height: row.height), alignment: .right)
        }
    }
}

final class Picker {
    var entries: [Entry] = []
    var current = 0
    var selected = 0
    var boards: [Board] = []
    var panels: [NSPanel] = []
    var timeout: Timer?
    var opened = 0

    func open() -> Bool {
        let snapshot = aerospace("eval", "list-windows --focused --format %{window-id} || echo -- NONE; echo -- ---; list-windows --all --format '%{window-id}|%{app-bundle-id}|%{window-title}'") ?? ""
        let (focused, listing) = parseSnapshot(snapshot)
        entries = sessionEntries(listing)
        guard entries.count > 1 else { return false }
        current = entries.firstIndex { $0.window == focused } ?? 0
        selected = current
        if current == 0 {
            if focused.isEmpty { try? FileManager.default.removeItem(atPath: statePath) }
            else { try? focused.write(toFile: statePath, atomically: true, encoding: .utf8) }
        }
        for screen in NSScreen.screens {
            let scale = min(1, screen.frame.width * 0.92 / Board.size(entries.count, 1).width)
            let board = Board(entries: entries, scale: scale)
            let origin = NSPoint(x: screen.frame.midX - board.frame.width / 2, y: screen.frame.midY - board.frame.height / 2)
            let panel = NSPanel(contentRect: NSRect(origin: origin, size: board.frame.size),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.level = .popUpMenu
            panel.ignoresMouseEvents = true
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            panel.contentView = board
            panel.orderFrontRegardless()
            boards.append(board)
            panels.append(panel)
        }
        opened += 1
        let opening = opened
        let local = current == 0 ? focused : (try? String(contentsOfFile: statePath, encoding: .utf8)) ?? ""
        var sources: [Int: CGWindowID] = [:]
        for (index, entry) in entries.enumerated() { sources[index] = CGWindowID(entry.window ?? local) }
        thumbnails(sources) { [unowned self] index, image in
            if opening == opened { boards.forEach { $0.thumbs[index] = image } }
        }
        return true
    }

    func advance(_ offset: Int) {
        if panels.isEmpty, !open() { return endPicking() }
        selected = (selected + offset + entries.count) % entries.count
        boards.forEach { $0.selected = selected }
        timeout?.invalidate()
        timeout = Timer.scheduledTimer(withTimeInterval: 10, repeats: false) { [unowned self] _ in close(nil) }
    }

    func command(_ name: String) {
        if workspaceCommands.contains(name) {
            if panels.isEmpty { sessionWorkspace(name) }
            return
        }
        switch name {
        case "next": advance(1)
        case "prev": advance(-1)
        case "commit" where panels.isEmpty: break
        case _ where panels.isEmpty: endPicking()
        case "commit": close(entries[selected])
        case "cancel": close(nil)
        default:
            let key = name == "pick-space" ? "" : String(name.dropFirst("pick-".count))
            close(entries.first { $0.key == key })
        }
    }

    func focus(_ target: Entry) {
        if let window = target.window {
            if aerospace("eval", "focus --window-id \(window); move-mouse window-lazy-center") == nil {
                aerospace("move-mouse", "window-lazy-center")
            }
            return
        }
        guard current != 0 else { return }
        let raw = aerospace("eval", "focus-back-and-forth; list-windows --focused --format %{window-id} || echo -- NONE")
        let focused = raw == "NONE" ? nil : raw
        if entries.contains(where: { $0.window != nil && $0.window == focused }),
           let local = (try? String(contentsOfFile: statePath, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines),
           !local.isEmpty {
            if aerospace("eval", "focus --window-id \(local); move-mouse window-lazy-center") == nil {
                aerospace("move-mouse", "window-lazy-center")
            }
            return
        }
        aerospace("move-mouse", "window-lazy-center")
    }

    func close(_ target: Entry?) {
        timeout?.invalidate()
        panels.forEach { $0.orderOut(nil) }
        panels = []
        boards = []
        if let target { focus(target) }
        endPicking()
    }
}

func endPicking() {
    DispatchQueue.global().async { run(karabiner, ["--set-variables", #"{"rustdesk_picking":0}"#]) }
}

#if !SESSIONS_TEST
let application = NSApplication.shared
application.setActivationPolicy(.accessory)
let picker = Picker()
if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }
let commands = ["next", "prev", "commit", "cancel", "pick-space"] + sessionKeys.map { "pick-\($0)" }
for name in commands + workspaceCommands {
    var token: Int32 = 0
    notify_register_dispatch(channel + name, &token, .main) { _ in picker.command(name) }
}
application.run()
#endif
