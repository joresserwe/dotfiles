import AppKit
import WebKit

struct Options {
    var webRoots: [URL] = []
    var data = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".local/share/market-gauge/bar")

    init(_ args: [String]) {
        var it = args.dropFirst().makeIterator()
        while let flag = it.next() {
            guard let value = it.next() else { break }
            let url = URL(fileURLWithPath: (value as NSString).expandingTildeInPath)
            switch flag {
            case "--web": webRoots.append(url)
            case "--data": data = url
            default: break
            }
        }
    }
}

final class FileScheme: NSObject, WKURLSchemeHandler {
    static let name = "marketbar"
    let options: Options

    init(_ options: Options) { self.options = options }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        let parts = url.path.split(separator: "/").map(String.init)
        var body: Data?
        if !parts.isEmpty, !parts.contains(where: { $0.hasPrefix(".") }) {
            let path = parts.joined(separator: "/")
            let roots = path.hasSuffix(".json") ? [options.data] : options.webRoots
            body = roots.lazy.compactMap { try? Data(contentsOf: $0.appendingPathComponent(path)) }.first
        }
        let ext = url.pathExtension.lowercased()
        let type: String
        switch ext {
        case "html": type = "text/html; charset=utf-8"
        case "css": type = "text/css; charset=utf-8"
        case "js", "jsx": type = "text/javascript; charset=utf-8"
        case "json": type = "application/json; charset=utf-8"
        case "woff2": type = "font/woff2"
        default: type = "application/octet-stream"
        }
        var headers = ["Content-Type": type]
        if ext == "json" {
            headers["Cache-Control"] = "no-store"
        }
        let response = HTTPURLResponse(url: url, statusCode: body == nil ? 404 : 200, httpVersion: "HTTP/1.1",
                                       headerFields: headers)!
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

final class Controller: NSObject, NSApplicationDelegate, WKNavigationDelegate {
    let options: Options
    let scheme: FileScheme
    let item = NSStatusBar.system.statusItem(withLength: 36)
    var bar: WKWebView!
    var barWindow: NSWindow!
    var barWidth: CGFloat = 36
    var snapping = false
    var snapAgain = false
    var clickPoint: NSPoint?
    var panel: KeyPanel?
    var panelView: WKWebView?
    var pinned = false
    var anchorRight: CGFloat?
    var dragOrigin: NSPoint?
    var outsideClicks: Any?
    var toneWatch: NSKeyValueObservation?
    var lastTone: String?
    var panelUnloadTask: DispatchWorkItem?
    var snapTask: DispatchWorkItem?
    var screensSleeping = false
    var ready: Set<ObjectIdentifier> = []
    let barHome = NSPoint(x: -20000, y: -20000)

    init(_ options: Options) {
        self.options = options
        scheme = FileScheme(options)
    }

    func makeWebView(_ view: String) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(scheme, forURLScheme: FileScheme.name)
        config.userContentController.add(Relay { [weak self] in self?.received($0) }, name: "market")
        if view == "bar" {
            config.preferences.inactiveSchedulingPolicy = .none
        }
        let web = WKWebView(frame: .zero, configuration: config)
        web.setValue(false, forKey: "drawsBackground")
        web.underPageBackgroundColor = .clear
        web.navigationDelegate = self
        web.load(URLRequest(url: URL(string: "\(FileScheme.name)://app/market-bar.html?view=\(view)")!))
        watchReady(web)
        return web
    }

    func watchReady(_ web: WKWebView) {
        let id = ObjectIdentifier(web)
        ready.remove(id)
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self, weak web] in
            guard let self, let web, !self.ready.contains(id) else { return }
            web.reload()
            self.watchReady(web)
        }
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        item.autosaveName = "market"
        guard let button = item.button else { return }
        bar = makeWebView("bar")
        barWindow = NSWindow(contentRect: NSRect(origin: barHome, size: NSSize(width: 800, height: 22)),
                             styleMask: .borderless, backing: .buffered, defer: false)
        barWindow.isOpaque = false
        barWindow.backgroundColor = .clear
        barWindow.ignoresMouseEvents = true
        barWindow.contentView = bar
        barWindow.orderBack(nil)
        NotificationCenter.default.addObserver(self, selector: #selector(sendBarHome),
                                               name: NSWindow.didMoveNotification, object: barWindow)
        NotificationCenter.default.addObserver(self, selector: #selector(sendBarHome),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        button.imagePosition = .imageOnly
        button.target = self
        button.action = #selector(clicked)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        toneWatch = button.observe(\.effectiveAppearance, options: [.initial, .new]) { [weak self] button, _ in
            DispatchQueue.main.async { self?.sendTone(button) }
        }
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(self, selector: #selector(screensDidSleep), name: NSWorkspace.screensDidSleepNotification, object: nil)
        ws.addObserver(self, selector: #selector(screensDidWake), name: NSWorkspace.screensDidWakeNotification, object: nil)
    }

    @objc func screensDidSleep() {
        screensSleeping = true
        bar?.evaluateJavaScript("window.marketSleep?.(true)")
        panelView?.evaluateJavaScript("window.marketSleep?.(true)")
    }

    @objc func screensDidWake() {
        screensSleeping = false
        bar?.evaluateJavaScript("window.marketSleep?.(false)")
        panelView?.evaluateJavaScript("window.marketSleep?.(false)")
    }

    @objc func sendBarHome() {
        if barWindow.frame.origin != barHome { barWindow.setFrameOrigin(barHome) }
    }

    func sendTone(_ button: NSStatusBarButton, force: Bool = false) {
        let tone = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? "dark" : "light"
        guard force || tone != lastTone else { return }
        lastTone = tone
        bar.evaluateJavaScript("window.marketTone?.('\(tone)')")
    }

    func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) {
        if web === bar, let button = item.button { sendTone(button, force: true) }
        if screensSleeping { web.evaluateJavaScript("window.marketSleep?.(true)") }
    }

    func snapBar() {
        guard !snapping else { snapAgain = true; return }
        snapping = true
        snapAgain = false
        let config = WKSnapshotConfiguration()
        config.rect = NSRect(x: 0, y: 0, width: barWidth, height: bar.bounds.height)
        bar.takeSnapshot(with: config) { [weak self] image, _ in
            guard let self else { return }
            self.snapping = false
            if let image {
                self.item.length = self.barWidth
                self.item.button?.image = image
            }
            if self.snapAgain { self.snapBar() }
        }
    }

    @objc func clicked() {
        clickPoint = NSEvent.mouseLocation
        if NSApp.currentEvent?.type == .rightMouseUp {
            let menu = NSMenu()
            menu.addItem(withTitle: "새로고침", action: #selector(reloadAll), keyEquivalent: "r").target = self
            menu.addItem(.separator())
            menu.addItem(withTitle: "종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            item.menu = menu
            item.button?.performClick(nil)
            item.menu = nil
            return
        }
        if panel?.isVisible == true { hidePanel() } else { showPanel() }
    }

    @objc func reloadAll() {
        bar.reload()
        watchReady(bar)
        if let panelView {
            panelView.reload()
            watchReady(panelView)
        }
    }

    func showPanel() {
        panelUnloadTask?.cancel()
        panelUnloadTask = nil
        if panel == nil {
            let web = makeWebView("panel")
            let made = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 860, height: 700),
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
        if !pinned { anchorRight = nil }
        place(panel, size: panel.frame.size)
        panelView?.evaluateJavaScript("window.marketVisible?.(true)")
        panel.orderFrontRegardless()
        panel.makeKey()
        watchOutside()
    }

    func hidePanel() {
        panel?.orderOut(nil)
        panelView?.evaluateJavaScript("window.marketVisible?.(false)")
        item.button?.highlight(false)
        if let outsideClicks { NSEvent.removeMonitor(outsideClicks) }
        outsideClicks = nil
        panelUnloadTask?.cancel()
        let task = DispatchWorkItem { [weak self] in
            guard let self, self.panel?.isVisible != true, !self.pinned else { return }
            if let web = self.panelView {
                self.ready.remove(ObjectIdentifier(web))
                web.configuration.userContentController.removeScriptMessageHandler(forName: "market")
            }
            self.panel?.contentView = nil
            self.panelView = nil
            self.panel = nil
        }
        panelUnloadTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: task)
    }

    func watchOutside() {
        if outsideClicks != nil { return }
        outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, !self.pinned else { return }
            self.hidePanel()
        }
    }

    var lastPanelWidth: CGFloat = 820

    func place(_ panel: NSPanel, size: NSSize) {
        let click = clickPoint ?? NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(click, $0.frame, false) }) ?? NSScreen.main else { return }
        let bounds = screen.visibleFrame
        let right: CGFloat
        if let anchorRight {
            right = anchorRight
        } else {
            let wanted = click.x + lastPanelWidth / 2
            right = min(bounds.maxX - 8, max(wanted, bounds.minX + size.width + 8))
            anchorRight = right
        }
        let top = pinned ? panel.frame.maxY : bounds.maxY - 6
        panel.setFrame(NSRect(x: right - size.width, y: top - size.height, width: size.width, height: size.height), display: true)
        panel.invalidateShadow()
    }

    func received(_ message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String,
              let web = message.webView else { return }
        let number = { (key: String) in CGFloat((body[key] as? NSNumber)?.doubleValue ?? 0) }
        switch type {
        case "ready":
            ready.insert(ObjectIdentifier(web))
        case "barChanged":
            let width = ceil(number("width"))
            item.isVisible = width > 0
            guard width > 0 else { return }
            barWidth = width
            snapTask?.cancel()
            let task = DispatchWorkItem { [weak self] in self?.snapBar() }
            snapTask = task
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: task)
        case "panelSize":
            guard let panel else { return }
            lastPanelWidth = number("panel")
            place(panel, size: NSSize(width: ceil(number("width")), height: ceil(number("height"))))
        case "pin":
            pinned = body["on"] as? Bool ?? false
            panel?.level = pinned ? .floating : .statusBar
            if !pinned {
                anchorRight = nil
                if let panel { place(panel, size: panel.frame.size) }
            }
        case "close":
            if !pinned { hidePanel() }
        case "dragStart":
            dragOrigin = panel?.frame.origin
        case "drag":
            guard let panel, let dragOrigin else { return }
            panel.setFrameOrigin(NSPoint(x: dragOrigin.x + number("dx"), y: dragOrigin.y - number("dy")))
        case "dragEnd":
            dragOrigin = nil
            anchorRight = panel?.frame.maxX
        case "storage":
            let other = web === bar ? panelView : bar
            let key = (body["key"] as? String) ?? ""
            let value = (body["value"] as? String) ?? ""
            guard let json = try? JSONSerialization.data(withJSONObject: [key, value]),
                  let args = String(data: json, encoding: .utf8) else { return }
            other?.evaluateJavaScript("window.marketStorage?.(...\(args))")
        default:
            break
        }
    }
}

UserDefaults.standard.register(defaults: ["NSStatusItem Preferred Position market": 400])
let app = NSApplication.shared
let controller = Controller(Options(CommandLine.arguments))
app.delegate = controller
app.setActivationPolicy(.accessory)
app.run()
