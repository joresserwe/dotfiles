import AppKit
import Foundation
import ImageIO
import QuartzCore
import WebKit

struct Options {
    var webRoots: [URL] = []

    init(_ args: [String]) {
        var it = args.dropFirst().makeIterator()
        while let flag = it.next() {
            guard let value = it.next() else { break }
            if flag == "--web" {
                webRoots.append(URL(fileURLWithPath: (value as NSString).expandingTildeInPath))
            }
        }
    }

    func file(_ name: String) -> Data? {
        webRoots.lazy.compactMap { try? Data(contentsOf: $0.appendingPathComponent(name)) }.first
    }
}

final class FileScheme: NSObject, WKURLSchemeHandler {
    static let name = "runnerbar"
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

final class CpuSampler {
    private var lastTicks: [UInt32]?

    func sample() -> Double {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        let ticks = [info.cpu_ticks.0, info.cpu_ticks.1, info.cpu_ticks.2, info.cpu_ticks.3]
        defer { lastTicks = ticks }
        guard let lastTicks else { return 0 }
        let delta = zip(ticks, lastTicks).map { Double($0 &- $1) }
        let total = delta.reduce(0, +)
        guard total > 0 else { return 0 }
        return (delta[Int(CPU_STATE_USER)] + delta[Int(CPU_STATE_SYSTEM)] + delta[Int(CPU_STATE_NICE)]) / total * 100
    }
}

struct RunnerSettings: Codable {
    var runnerId: String = "cat"
    var rainbow: Bool = true
    var invertSpeed: Bool = false
    var urls: [String] = (0..<5).map {
        "https://cdn.jsdelivr.net/gh/Kyome22/menubar_runcat@master/resources/cat/png/\($0).png"
    }
    var tint: Bool = true

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let def = RunnerSettings()
        runnerId = try c.decodeIfPresent(String.self, forKey: .runnerId) ?? def.runnerId
        rainbow = try c.decodeIfPresent(Bool.self, forKey: .rainbow) ?? def.rainbow
        invertSpeed = try c.decodeIfPresent(Bool.self, forKey: .invertSpeed) ?? def.invertSpeed
        urls = try c.decodeIfPresent([String].self, forKey: .urls) ?? def.urls
        tint = try c.decodeIfPresent(Bool.self, forKey: .tint) ?? def.tint
    }
}

struct RunnerStatePayload: Codable {
    var runnerId: String
    var rainbow: Bool
    var invertSpeed: Bool
    var cpu: Double
    var fps: Double
    var loading: Bool
}

struct DecodedRunner {
    let frames: [CGImage]
    let drawSize: NSSize
    let pad: CGFloat
    let tint: Bool
}

final class FrameLoader {
    private let cacheDir: URL
    let queue = DispatchQueue(label: "com.dotfiles.runner-bar.loader", qos: .userInitiated)
    private let session: URLSession
    private let maxFrames = 20
    private let targetHeight: CGFloat = 20

    init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        cacheDir = home.appendingPathComponent(".cache/runner-bar", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 20
        session = URLSession(configuration: config)
    }

    func load(id: String, urls: [String], tint: Bool, completion: @escaping (DecodedRunner?) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            let decoded = self.fetchAndDecode(id: id, urls: urls, tint: tint)
            DispatchQueue.main.async {
                completion(decoded)
            }
        }
    }

    func prepareFrames(decoded: DecodedRunner, rainbow: Bool, isDarkBar: Bool, completion: @escaping ([CGImage]) -> Void) {
        if !decoded.tint {
            completion(decoded.frames)
            return
        }
        queue.async {
            let frames = Self.buildTintedFrames(decoded: decoded, rainbow: rainbow, isDarkBar: isDarkBar)
            DispatchQueue.main.async {
                completion(frames)
            }
        }
    }

    private static func tintCG(_ cg: CGImage, color: CGColor, space: CGColorSpace) -> CGImage? {
        let w = cg.width
        let h = cg.height
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        ctx.clip(to: rect, mask: cg)
        ctx.setFillColor(color)
        ctx.fill(rect)
        return ctx.makeImage()
    }

    private static func buildTintedFrames(decoded: DecodedRunner, rainbow: Bool, isDarkBar: Bool) -> [CGImage] {
        let cs = CGColorSpaceCreateDeviceRGB()
        if rainbow {
            let steps = 18
            let sat: CGFloat = isDarkBar ? 0.58 : 0.78
            let bri: CGFloat = isDarkBar ? 0.98 : 0.68
            var all: [CGImage] = []
            all.reserveCapacity(steps * decoded.frames.count)
            for s in 0..<steps {
                let color = NSColor(calibratedHue: CGFloat(s) / CGFloat(steps), saturation: sat, brightness: bri, alpha: 1.0).cgColor
                for cg in decoded.frames {
                    if let tinted = tintCG(cg, color: color, space: cs) { all.append(tinted) }
                }
            }
            return all.isEmpty ? decoded.frames : all
        } else {
            let mono = (isDarkBar ? NSColor(white: 0.96, alpha: 1) : NSColor(white: 0.1, alpha: 1)).cgColor
            let tinted = decoded.frames.compactMap { tintCG($0, color: mono, space: cs) }
            return tinted.isEmpty ? decoded.frames : tinted
        }
    }

    private func fetchRemote(_ url: URL) -> Data? {
        var fetched: Data?
        let sem = DispatchSemaphore(value: 0)
        let task = session.dataTask(with: url) { data, response, _ in
            if let http = response as? HTTPURLResponse {
                if (200..<300).contains(http.statusCode) { fetched = data }
            } else if response != nil {
                fetched = data
            }
            sem.signal()
        }
        task.resume()
        _ = sem.wait(timeout: .now() + 25)
        return fetched
    }

    private func fetchAndDecode(id: String, urls: [String], tint: Bool) -> DecodedRunner? {
        var rawCGs: [CGImage] = []
        let dir = cacheDir.appendingPathComponent(id, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        for (idx, rawURL) in urls.enumerated() {
            guard let url = URL(string: rawURL) else { continue }
            let ext = url.pathExtension.isEmpty ? "bin" : url.pathExtension
            let cached = dir.appendingPathComponent("\(idx).\(ext)")
            var data = try? Data(contentsOf: cached)
            if data == nil || data?.isEmpty == true {
                if let fetched = fetchRemote(url), !fetched.isEmpty {
                    data = fetched
                    try? fetched.write(to: cached, options: .atomic)
                }
            }
            guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil) else { continue }
            let count = CGImageSourceGetCount(source)
            if count <= 1 {
                if let cg = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                    rawCGs.append(cg)
                }
            } else {
                let step = max(1, Int(ceil(Double(count) / Double(maxFrames))))
                var i = 0
                while i < count {
                    if let cg = CGImageSourceCreateImageAtIndex(source, i, nil) {
                        rawCGs.append(cg)
                    }
                    i += step
                }
            }
        }

        guard !rawCGs.isEmpty else { return nil }
        let box = unionOpaqueBounds(rawCGs)
        let cropW = max(1, box.width)
        let cropH = max(1, box.height)
        let aspect = cropW / cropH
        let drawH = targetHeight
        let drawW = max(14, min(38, (drawH * aspect).rounded()))
        let scale: CGFloat = 2.0
        let pxW = Int((drawW * scale).rounded())
        let pxH = Int((drawH * scale).rounded())
        let cs = CGColorSpaceCreateDeviceRGB()

        let scaled: [CGImage] = rawCGs.compactMap { cg in
            let cropped = cg.cropping(to: box) ?? cg
            guard let ctx = CGContext(
                data: nil, width: pxW, height: pxH, bitsPerComponent: 8, bytesPerRow: 0,
                space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            ctx.interpolationQuality = .high
            ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: pxW, height: pxH))
            return ctx.makeImage()
        }
        guard !scaled.isEmpty else { return nil }
        return DecodedRunner(frames: scaled, drawSize: NSSize(width: drawW, height: drawH), pad: 6, tint: tint)
    }

    private func unionOpaqueBounds(_ images: [CGImage]) -> CGRect {
        var minX = Int.max
        var minY = Int.max
        var maxX = -1
        var maxY = -1
        let baseW = images[0].width
        let baseH = images[0].height

        for cg in images where cg.width == baseW && cg.height == baseH {
            guard let b = opaqueBounds(cg) else { continue }
            minX = min(minX, b.minX)
            minY = min(minY, b.minY)
            maxX = max(maxX, b.maxX)
            maxY = max(maxY, b.maxY)
        }
        if maxX < minX || maxY < minY {
            return CGRect(x: 0, y: 0, width: baseW, height: baseH)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    private func opaqueBounds(_ cg: CGImage) -> (minX: Int, minY: Int, maxX: Int, maxY: Int)? {
        let w = cg.width
        let h = cg.height
        guard w > 0, h > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))

        var minX = w
        var minY = h
        var maxX = -1
        var maxY = -1
        for y in 0..<h {
            let row = y * w * 4
            for x in 0..<w {
                if pixels[row + x * 4 + 3] > 8 {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }
        return maxX < 0 ? nil : (minX, minY, maxX, maxY)
    }
}

final class Controller: NSObject, NSApplicationDelegate, WKNavigationDelegate {
    let options: Options
    let scheme: FileScheme
    let cpuSampler = CpuSampler()
    let loader = FrameLoader()
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let settingsURL: URL
    let ioQueue = DispatchQueue(label: "com.dotfiles.runner-bar.io", qos: .utility)

    var settings = RunnerSettings()
    var decoded: DecodedRunner?
    var spriteLayer = CALayer()
    var isDarkBar = true
    var toneWatch: NSKeyValueObservation?
    var currentCpu: Double = 0
    var currentFps: Double = 5.0
    var loading = false
    var loadGeneration = 0
    var animGeneration = 0
    var frames: [CGImage] = []
    var frameIndex = 0
    var frameTimer: Timer?
    var frameFps: Double = 0
    var userIdle = false

    var cpuTimer: Timer?
    var screensSleeping = false
    var panel: KeyPanel?
    var panelView: WKWebView?
    var clickPoint: NSPoint?
    var outsideClicks: Any?

    init(_ options: Options) {
        self.options = options
        self.scheme = FileScheme(options)
        let configDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/runner-bar", isDirectory: true)
        try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        self.settingsURL = configDir.appendingPathComponent("settings.json")
        super.init()
        if let data = try? Data(contentsOf: settingsURL),
           let decoded = try? JSONDecoder().decode(RunnerSettings.self, from: data) {
            self.settings = decoded
        }
    }

    func saveSettings() {
        let snapshot = settings
        let url = settingsURL
        ioQueue.async {
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        item.autosaveName = "runnerbar"
        guard let button = item.button else { return }
        button.wantsLayer = true
        button.imagePosition = .imageOnly
        button.target = self
        button.action = #selector(clicked)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        spriteLayer.contentsScale = 2.0
        spriteLayer.contentsGravity = .resizeAspect
        button.layer?.addSublayer(spriteLayer)

        isDarkBar = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        toneWatch = button.observe(\.effectiveAppearance, options: [.new]) { [weak self] btn, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                let dark = btn.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                guard dark != self.isDarkBar else { return }
                self.isDarkBar = dark
                self.installLayerAnimation()
            }
        }

        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(self, selector: #selector(screensDidSleep), name: NSWorkspace.screensDidSleepNotification, object: nil)
        ws.addObserver(self, selector: #selector(screensDidWake), name: NSWorkspace.screensDidWakeNotification, object: nil)

        loadActiveRunner()
        _ = cpuSampler.sample()
        startCpuTimer()
    }

    func startCpuTimer() {
        guard cpuTimer == nil else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.sampleCpu()
        }
        timer.tolerance = 0.4
        cpuTimer = timer
    }

    func stopCpuTimer() {
        cpuTimer?.invalidate()
        cpuTimer = nil
    }

    @objc func screensDidSleep() {
        guard !screensSleeping else { return }
        screensSleeping = true
        stopCpuTimer()
        stopFrames()
    }

    @objc func screensDidWake() {
        guard screensSleeping else { return }
        screensSleeping = false
        userIdle = false
        startFrames()
        _ = cpuSampler.sample()
        startCpuTimer()
    }

    func updateFpsFromCpu() {
        let fraction = min(1.0, max(0.0, currentCpu / 100.0))
        currentFps = settings.invertSpeed
            ? 25.0 - (25.0 - 4.0) * fraction
            : 4.0 + (25.0 - 4.0) * fraction
        updateFrameRate()
    }

    func sampleCpu() {
        currentCpu = cpuSampler.sample()
        updateFpsFromCpu()
        updateIdle()
        if panel?.isVisible == true {
            pushPanelState()
        }
    }

    func installLayerAnimation() {
        guard let decoded, !decoded.frames.isEmpty, let button = item.button else { return }
        let canvasW = decoded.drawSize.width + decoded.pad * 2
        item.length = canvasW
        let barH = button.bounds.height > 0 ? button.bounds.height : 22
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        spriteLayer.frame = CGRect(
            x: decoded.pad,
            y: (barH - decoded.drawSize.height) / 2,
            width: decoded.drawSize.width,
            height: decoded.drawSize.height
        )
        CATransaction.commit()

        animGeneration += 1
        let gen = animGeneration
        loader.prepareFrames(decoded: decoded, rainbow: settings.rainbow, isDarkBar: isDarkBar) { [weak self] animFrames in
            guard let self, self.animGeneration == gen else { return }
            self.applyLayerFrames(animFrames)
        }
    }

    private func applyLayerFrames(_ animFrames: [CGImage]) {
        frames = animFrames
        frameIndex = 0
        spriteLayer.contents = animFrames.first
        startFrames()
    }

    // A Core Animation keyframe animation makes WindowServer composite at the display's
    // refresh rate for as long as it runs, even while the sprite shows the same frame.
    func startFrames() {
        stopFrames()
        guard frames.count > 1, !screensSleeping, !userIdle else { return }
        let timer = Timer(timeInterval: 1.0 / currentFps, repeats: true) { [weak self] _ in self?.nextFrame() }
        timer.tolerance = 0.1 / currentFps
        RunLoop.main.add(timer, forMode: .common)
        frameTimer = timer
        frameFps = currentFps
    }

    func stopFrames() {
        frameTimer?.invalidate()
        frameTimer = nil
    }

    func nextFrame() {
        frameIndex = (frameIndex + 1) % frames.count
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        spriteLayer.contents = frames[frameIndex]
        CATransaction.commit()
    }

    func updateFrameRate() {
        guard frameTimer != nil, abs(frameFps - currentFps) > 0.5 else { return }
        startFrames()
    }

    func updateIdle() {
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) > 60
        guard idle != userIdle else { return }
        userIdle = idle
        if idle { stopFrames() } else { startFrames() }
    }

    func loadActiveRunner() {
        loadGeneration += 1
        let gen = loadGeneration
        loading = true
        pushPanelState()
        let tint = settings.tint
        loader.load(id: settings.runnerId, urls: settings.urls, tint: tint) { [weak self] result in
            guard let self, self.loadGeneration == gen else { return }
            self.loading = false
            if let result {
                self.decoded = result
                self.installLayerAnimation()
            }
            self.pushPanelState()
        }
    }

    @objc func clicked() {
        clickPoint = NSEvent.mouseLocation
        if NSApp.currentEvent?.type == .rightMouseUp {
            let menu = NSMenu()
            menu.addItem(withTitle: "종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            item.menu = menu
            item.button?.performClick(nil)
            item.menu = nil
            return
        }
        if panel?.isVisible == true { hidePanel() } else { showPanel() }
    }

    func makePanelWebView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(scheme, forURLScheme: FileScheme.name)
        config.userContentController.add(Relay { [weak self] in self?.received($0) }, name: "runnerbar")
        let web = WKWebView(frame: .zero, configuration: config)
        web.setValue(false, forKey: "drawsBackground")
        web.underPageBackgroundColor = .clear
        web.navigationDelegate = self
        web.load(URLRequest(url: URL(string: "\(FileScheme.name)://app/runner-bar.html")!))
        return web
    }

    func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) {
        pushPanelState()
    }

    func pushPanelState() {
        guard let panelView else { return }
        let payload = RunnerStatePayload(
            runnerId: settings.runnerId,
            rainbow: settings.rainbow,
            invertSpeed: settings.invertSpeed,
            cpu: currentCpu,
            fps: currentFps,
            loading: loading
        )
        guard let data = try? JSONEncoder().encode(payload),
              let json = String(data: data, encoding: .utf8) else { return }
        panelView.evaluateJavaScript("window.runnerRender?.(\(json))")
    }

    func showPanel() {
        if panel == nil {
            let web = makePanelWebView()
            let made = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 390),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            made.isOpaque = false
            made.backgroundColor = .clear
            made.hasShadow = true
            made.level = .statusBar
            made.isReleasedWhenClosed = false
            made.hidesOnDeactivate = false
            made.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            made.contentView = web
            panel = made
            panelView = web
        }
        guard let panel else { return }
        place(panel, size: panel.frame.size)
        pushPanelState()
        panel.orderFrontRegardless()
        panel.makeKey()
        watchOutside()
    }

    func hidePanel() {
        panel?.orderOut(nil)
        item.button?.highlight(false)
        if let outsideClicks { NSEvent.removeMonitor(outsideClicks) }
        outsideClicks = nil
        panelView?.configuration.userContentController.removeScriptMessageHandler(forName: "runnerbar")
        panel?.contentView = nil
        panelView = nil
        panel = nil
    }

    func watchOutside() {
        if outsideClicks != nil { return }
        outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.hidePanel()
        }
    }

    func place(_ panel: NSPanel, size: NSSize) {
        let click = clickPoint ?? NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(click, $0.frame, false) }) ?? NSScreen.main else { return }
        let bounds = screen.visibleFrame
        let wanted = click.x + size.width / 2
        let right = min(bounds.maxX - 8, max(wanted, bounds.minX + size.width + 8))
        let top = bounds.maxY - 6
        panel.setFrame(NSRect(x: right - size.width, y: top - size.height, width: size.width, height: size.height), display: true)
        panel.invalidateShadow()
    }

    func received(_ message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        let number = { (key: String) in CGFloat((body[key] as? NSNumber)?.doubleValue ?? 0) }
        switch type {
        case "ready":
            pushPanelState()
        case "panelSize":
            guard let panel else { return }
            place(panel, size: NSSize(width: max(300, ceil(number("width"))), height: max(180, ceil(number("height")))))
        case "select":
            guard let id = body["id"] as? String,
                  let urls = body["urls"] as? [String], !urls.isEmpty else { return }
            settings.runnerId = id
            settings.urls = urls
            settings.tint = body["tint"] as? Bool ?? false
            saveSettings()
            loadActiveRunner()
        case "rainbow":
            settings.rainbow = body["on"] as? Bool ?? true
            saveSettings()
            installLayerAnimation()
            pushPanelState()
        case "invertSpeed":
            settings.invertSpeed = body["on"] as? Bool ?? false
            saveSettings()
            updateFpsFromCpu()
            pushPanelState()
        case "close":
            hidePanel()
        default:
            break
        }
    }
}

UserDefaults.standard.register(defaults: ["NSStatusItem Preferred Position runnerbar": 520])
let app = NSApplication.shared
let controller = Controller(Options(CommandLine.arguments))
app.delegate = controller
app.setActivationPolicy(.accessory)
app.run()
