import AppKit
import Foundation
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
    static let name = "aibar"
    let options: Options

    init(_ options: Options) { self.options = options }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        let parts = url.path.split(separator: "/").map(String.init)
        let body = parts.isEmpty || parts.contains(where: { $0.hasPrefix(".") }) ? nil : options.file(parts.joined(separator: "/"))
        let type: String
        switch url.pathExtension {
        case "html": type = "text/html; charset=utf-8"
        case "css": type = "text/css; charset=utf-8"
        case "js": type = "text/javascript; charset=utf-8"
        case "woff2": type = "font/woff2"
        default: type = "application/octet-stream"
        }
        let response = HTTPURLResponse(url: url, statusCode: body == nil ? 404 : 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": type, "Cache-Control": "no-store"])!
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

struct WindowQuota: Codable {
    var usedPercent: Double
    var resetsAt: String?
    var windowMinutes: Int?
}

struct ProviderQuota: Codable {
    var id: String
    var name: String
    var short: String
    var plan: String?
    var h5: WindowQuota?
    var d7: WindowQuota?
    var updatedAt: String?
    var error: String?
    var loading: Bool
}

struct AiSettings: Codable {
    var style: String = "bars"
    var showReset: Bool = false
    var showUsed: Bool = true
    var enabled: [String: Bool] = [
        "antigravity": true,
        "claude": true,
        "codex": true,
        "kiro": false,
    ]
}

struct AiState: Codable {
    var providers: [ProviderQuota]
    var settings: AiSettings
    var refreshing: Bool
    var lastRefreshAt: String?
}

final class UsageCollector {
    static let providerOrder: [(id: String, name: String, short: String, source: String?, defaultEnabled: Bool)] = [
        ("antigravity", "Antigravity", "AGY", nil, true),
        ("claude", "Claude", "CLD", "cli", true),
        ("codex", "Codex", "CDX", nil, true),
        ("kiro", "Kiro", "KRO", nil, false),
    ]

    let cacheURL: URL
    let settingsURL: URL
    private let workQueue = DispatchQueue(label: "com.dotfiles.ai-bar.collector", attributes: .concurrent)
    private let lock = NSLock()
    private let formatterLock = NSLock()
    private let isoFormatter = ISO8601DateFormatter()
    private let posixLocale = Locale(identifier: "en_US_POSIX")
    private var dateFormatters: [String: DateFormatter] = [:]
    private var isFetching = false
    private var pendingRefresh = false

    init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let cacheDir = home.appendingPathComponent(".cache/ai-bar", isDirectory: true)
        let configDir = home.appendingPathComponent(".config/ai-bar", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        cacheURL = cacheDir.appendingPathComponent("usage.json")
        settingsURL = configDir.appendingPathComponent("settings.json")
    }

    func loadSettings() -> AiSettings {
        guard let data = try? Data(contentsOf: settingsURL),
              let decoded = try? JSONDecoder().decode(AiSettings.self, from: data) else {
            return AiSettings()
        }
        var merged = decoded
        for spec in Self.providerOrder where merged.enabled[spec.id] == nil {
            merged.enabled[spec.id] = spec.defaultEnabled
        }
        return merged
    }

    func saveSettings(_ settings: AiSettings) {
        if let data = try? JSONEncoder().encode(settings) {
            try? data.write(to: settingsURL, options: .atomic)
        }
    }

    func loadCachedProviders(enabled: [String: Bool]) -> (providers: [ProviderQuota], lastRefreshAt: String?) {
        if let data = try? Data(contentsOf: cacheURL),
           let cached = try? JSONDecoder().decode(CachedPayload.self, from: data) {
            let map = Dictionary(uniqueKeysWithValues: cached.providers.map { ($0.id, $0) })
            let ordered = Self.providerOrder.map { spec -> ProviderQuota in
                let isOn = enabled[spec.id] ?? spec.defaultEnabled
                if var item = map[spec.id] {
                    item.loading = false
                    if !isOn { item.error = nil }
                    return item
                }
                return ProviderQuota(id: spec.id, name: spec.name, short: spec.short,
                                     plan: nil, h5: nil, d7: nil, updatedAt: nil, error: nil, loading: isOn)
            }
            return (ordered, cached.lastRefreshAt)
        }
        let initial = Self.providerOrder.map { spec -> ProviderQuota in
            let isOn = enabled[spec.id] ?? spec.defaultEnabled
            return ProviderQuota(id: spec.id, name: spec.name, short: spec.short,
                                 plan: nil, h5: nil, d7: nil, updatedAt: nil, error: nil, loading: isOn)
        }
        return (initial, nil)
    }

    private struct CachedPayload: Codable {
        var providers: [ProviderQuota]
        var lastRefreshAt: String?
    }

    func saveCache(providers: [ProviderQuota], lastRefreshAt: String?) {
        let payload = CachedPayload(providers: providers, lastRefreshAt: lastRefreshAt)
        if let data = try? JSONEncoder().encode(payload) {
            try? data.write(to: cacheURL, options: .atomic)
        }
    }

    private func resolveBinary() -> String? {
        let candidates = [
            "/opt/homebrew/bin/codexbar",
            "/usr/local/bin/codexbar",
            "/Applications/CodexBar.app/Contents/Helpers/CodexBarCLI",
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private func makeEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let home = NSHomeDirectory()
        let extraPath = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        env["PATH"] = env["PATH"].map { "\(extraPath):\($0)" } ?? extraPath
        env["CLAUDE_CONFIG_DIR"] = env["CLAUDE_CONFIG_DIR"] ?? "\(home)/.local/share/claude"
        env["CODEX_HOME"] = env["CODEX_HOME"] ?? "\(home)/.local/share/codex"
        env["NPM_CONFIG_USERCONFIG"] = env["NPM_CONFIG_USERCONFIG"] ?? "\(home)/.config/npm/npmrc"
        env["NPM_CONFIG_CACHE"] = env["NPM_CONFIG_CACHE"] ?? "\(home)/.cache/npm"
        env["LANG"] = env["LANG"] ?? "en_US.UTF-8"
        env["TERM"] = env["TERM"] ?? "xterm-256color"
        env["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"
        return env
    }

    private func isoString(from date: Date = Date()) -> String {
        formatterLock.lock()
        defer { formatterLock.unlock() }
        return isoFormatter.string(from: date)
    }

    private func isoDate(from string: String) -> Date? {
        formatterLock.lock()
        defer { formatterLock.unlock() }
        return isoFormatter.date(from: string)
    }

    private func parseDate(_ text: String, format: String, timeZone: TimeZone) -> Date? {
        formatterLock.lock()
        defer { formatterLock.unlock() }
        let df: DateFormatter
        if let existing = dateFormatters[format] {
            df = existing
        } else {
            let created = DateFormatter()
            created.locale = posixLocale
            created.dateFormat = format
            dateFormatters[format] = created
            df = created
        }
        df.timeZone = timeZone
        return df.date(from: text)
    }

    func refreshAll(
        existing: [ProviderQuota],
        enabled: [String: Bool],
        onPartial: @escaping (ProviderQuota) -> Void,
        onComplete: @escaping (String, Bool) -> Void
    ) {
        lock.lock()
        if isFetching {
            pendingRefresh = true
            lock.unlock()
            return
        }
        isFetching = true
        pendingRefresh = false
        lock.unlock()

        let existingMap = Dictionary(uniqueKeysWithValues: existing.map { ($0.id, $0) })
        let activeSpecs = Self.providerOrder.filter { enabled[$0.id] ?? $0.defaultEnabled }

        if activeSpecs.isEmpty {
            lock.lock()
            let rerun = pendingRefresh
            isFetching = false
            pendingRefresh = false
            lock.unlock()
            DispatchQueue.main.async { [weak self] in
                onComplete(self?.isoString() ?? "", rerun)
            }
            return
        }

        let group = DispatchGroup()
        let binary = resolveBinary()

        for spec in activeSpecs {
            group.enter()
            workQueue.async { [weak self] in
                defer { group.leave() }
                guard let self else { return }
                let previous = existingMap[spec.id]
                let result: ProviderQuota
                if let binary {
                    result = self.fetchProvider(binary: binary, spec: spec, previous: previous)
                } else {
                    result = ProviderQuota(
                        id: spec.id, name: spec.name, short: spec.short,
                        plan: previous?.plan, h5: previous?.h5, d7: previous?.d7,
                        updatedAt: previous?.updatedAt,
                        error: "codexbar CLI not found",
                        loading: false
                    )
                }
                DispatchQueue.main.async {
                    onPartial(result)
                }
            }
        }

        group.notify(queue: .main) { [weak self] in
            var rerun = false
            var ts = ""
            if let self {
                self.lock.lock()
                rerun = self.pendingRefresh
                self.isFetching = false
                self.pendingRefresh = false
                self.lock.unlock()
                ts = self.isoString()
            }
            onComplete(ts, rerun)
        }
    }

    private func fetchProvider(
        binary: String,
        spec: (id: String, name: String, short: String, source: String?, defaultEnabled: Bool),
        previous: ProviderQuota?
    ) -> ProviderQuota {
        var args = ["usage", "--provider", spec.id, "--format", "json"]
        if let source = spec.source {
            args += ["--source", source]
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: binary)
        proc.arguments = args
        proc.environment = makeEnvironment()

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        var stdoutData = Data()
        var stderrData = Data()
        let readGroup = DispatchGroup()
        let waitSem = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in waitSem.signal() }

        do {
            try proc.run()
        } catch {
            proc.terminationHandler = nil
            return fallback(spec: spec, previous: previous, message: "실행 실패")
        }

        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            stdoutData = outPipe.fileHandleForReading.readDataToEndOfFile()
            readGroup.leave()
        }
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            stderrData = errPipe.fileHandleForReading.readDataToEndOfFile()
            readGroup.leave()
        }

        let deadline = DispatchTime.now() + .seconds(25)
        if waitSem.wait(timeout: deadline) == .timedOut {
            proc.terminate()
            return fallback(spec: spec, previous: previous, message: "조회 시간 초과")
        }
        readGroup.wait()

        guard let parsed = parseCodexBarJSON(data: stdoutData, spec: spec, previous: previous) else {
            let errText = String(data: stderrData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let shortErr = errText.isEmpty ? "응답 파싱 실패" : String(errText.prefix(80))
            return fallback(spec: spec, previous: previous, message: shortErr)
        }
        return parsed
    }

    private func fallback(
        spec: (id: String, name: String, short: String, source: String?, defaultEnabled: Bool),
        previous: ProviderQuota?,
        message: String
    ) -> ProviderQuota {
        ProviderQuota(
            id: spec.id, name: spec.name, short: spec.short,
            plan: previous?.plan, h5: previous?.h5, d7: previous?.d7,
            updatedAt: previous?.updatedAt,
            error: message,
            loading: false
        )
    }

    private func parseCodexBarJSON(
        data: Data,
        spec: (id: String, name: String, short: String, source: String?, defaultEnabled: Bool),
        previous: ProviderQuota?
    ) -> ProviderQuota? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let entry = root.first else { return nil }

        if let err = entry["error"] as? [String: Any],
           let msg = err["message"] as? String {
            return fallback(spec: spec, previous: previous, message: String(msg.prefix(90)))
        }

        guard let usage = entry["usage"] as? [String: Any] else { return nil }
        let plan = (usage["loginMethod"] as? String)
            ?? ((usage["identity"] as? [String: Any])?["loginMethod"] as? String)
        let updatedAt = (usage["updatedAt"] as? String) ?? isoString()

        var h5: WindowQuota?
        var d7: WindowQuota?

        let now = Date()

        func parseResetDescription(_ desc: String?) -> String? {
            guard let desc else { return nil }
            let beforeDot = desc.components(separatedBy: "·").first ?? desc
            var text = beforeDot.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.lowercased().hasPrefix("resets ") {
                text = String(text.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
            } else if text.lowercased().hasPrefix("reset ") {
                text = String(text.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if text.lowercased().hasPrefix("on ") {
                text = String(text.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines)
            }

            var tz = TimeZone.current
            if let open = text.lastIndex(of: "("), let close = text.lastIndex(of: ")"), open < close {
                let tzName = String(text[text.index(after: open)..<close]).trimmingCharacters(in: .whitespacesAndNewlines)
                if let parsedTZ = TimeZone(identifier: tzName) {
                    tz = parsedTZ
                }
                text = String(text[..<open]).trimmingCharacters(in: .whitespacesAndNewlines)
            }

            text = text.replacingOccurrences(of: " at ", with: " ", options: .caseInsensitive)
            text = text.replacingOccurrences(of: ",", with: "")
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = tz

            let timeOnlyFormats = ["h:mma", "ha", "H:mm"]
            for fmt in timeOnlyFormats {
                if let t = parseDate(text, format: fmt, timeZone: tz) {
                    let tc = cal.dateComponents([.hour, .minute], from: t)
                    var dc = cal.dateComponents([.year, .month, .day], from: now)
                    dc.hour = tc.hour
                    dc.minute = tc.minute
                    dc.second = 0
                    if var candidate = cal.date(from: dc) {
                        if candidate <= now {
                            candidate = cal.date(byAdding: .day, value: 1, to: candidate) ?? candidate
                        }
                        return isoString(from: candidate)
                    }
                }
            }

            let dateTimeFormats = ["MMM d h:mma", "MMM d ha", "MMM d H:mm", "MMM d yyyy h:mma", "MMM d yyyy ha"]
            for fmt in dateTimeFormats {
                if let parsed = parseDate(text, format: fmt, timeZone: tz) {
                    var dc = cal.dateComponents([.year, .month, .day, .hour, .minute], from: parsed)
                    if !fmt.contains("yyyy") {
                        dc.year = cal.component(.year, from: now)
                    }
                    dc.second = 0
                    if var candidate = cal.date(from: dc) {
                        if !fmt.contains("yyyy"), candidate.timeIntervalSince(now) < -86400 * 180 {
                            candidate = cal.date(byAdding: .year, value: 1, to: candidate) ?? candidate
                        }
                        return isoString(from: candidate)
                    }
                }
            }

            let monthDayFormats = ["M/d/yyyy", "M/d"]
            for fmt in monthDayFormats {
                if let parsed = parseDate(text, format: fmt, timeZone: tz) {
                    var dc = cal.dateComponents([.year, .month, .day], from: parsed)
                    if !fmt.contains("yyyy") {
                        dc.year = cal.component(.year, from: now)
                    }
                    dc.hour = 0
                    dc.minute = 0
                    dc.second = 0
                    if var candidate = cal.date(from: dc) {
                        if !fmt.contains("yyyy"), candidate <= now {
                            candidate = cal.date(byAdding: .year, value: 1, to: candidate) ?? candidate
                        }
                        return isoString(from: candidate)
                    }
                }
            }
            return nil
        }

        func extractWindow(_ dict: [String: Any]?) -> WindowQuota? {
            guard let dict, let used = (dict["usedPercent"] as? NSNumber)?.doubleValue else { return nil }
            let resetsAt = (dict["resetsAt"] as? String) ?? parseResetDescription(dict["resetDescription"] as? String)
            let mins = (dict["windowMinutes"] as? NSNumber)?.intValue
            return WindowQuota(usedPercent: max(0, min(100, used)), resetsAt: resetsAt, windowMinutes: mins)
        }

        func classify(_ win: WindowQuota?, hint: String = "") {
            guard let win else { return }
            let mins = win.windowMinutes ?? 0
            let low = hint.lowercased()
            if mins > 0 && mins <= 480 || low.contains("5h") || low.contains("5-hour") || low.contains("session") {
                if h5 == nil { h5 = win }
            } else if mins >= 1440 || low.contains("week") || low.contains("7d") {
                if d7 == nil { d7 = win }
            }
        }

        let primaryWin = extractWindow(usage["primary"] as? [String: Any])
        let secondaryWin = extractWindow(usage["secondary"] as? [String: Any])

        if spec.id == "kiro" {
            if var monthly = primaryWin ?? secondaryWin {
                if (monthly.windowMinutes ?? 0) <= 0 {
                    monthly.windowMinutes = 43200
                }
                d7 = monthly
            }
        } else {
            if let extras = usage["extraRateWindows"] as? [[String: Any]] {
                for item in extras {
                    let id = (item["id"] as? String) ?? ""
                    let title = (item["title"] as? String) ?? ""
                    if id.contains("scoped") { continue }
                    classify(extractWindow(item["window"] as? [String: Any]), hint: "\(id) \(title)")
                }
            }

            classify(primaryWin, hint: "primary")
            classify(secondaryWin, hint: "secondary")

            if h5 == nil, let primaryWin, d7 == nil {
                d7 = primaryWin
            }
        }

        func preserveReset(_ current: WindowQuota?, _ prev: WindowQuota?) -> WindowQuota? {
            guard var cur = current else { return nil }
            if (cur.resetsAt ?? "").isEmpty,
               let prevReset = prev?.resetsAt,
               let prevDate = isoDate(from: prevReset),
               prevDate > now {
                cur.resetsAt = prevReset
            }
            return cur
        }
        h5 = preserveReset(h5, previous?.h5)
        d7 = preserveReset(d7, previous?.d7)

        return ProviderQuota(
            id: spec.id,
            name: spec.name,
            short: spec.short,
            plan: plan,
            h5: h5,
            d7: d7,
            updatedAt: updatedAt,
            error: nil,
            loading: false
        )
    }
}

final class Controller: NSObject, NSApplicationDelegate, WKNavigationDelegate {
    let options: Options
    let scheme: FileScheme
    let collector = UsageCollector()
    let item = NSStatusBar.system.statusItem(withLength: 80)

    var bar: WKWebView!
    var barWindow: NSWindow!
    var barWidth: CGFloat = 80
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
    var barPushTask: DispatchWorkItem?
    var snapTask: DispatchWorkItem?
    var ready: Set<ObjectIdentifier> = []
    var refreshTimer: Timer?
    var minuteTimer: Timer?
    var lastRefreshDate: Date?
    let barHome = NSPoint(x: -20000, y: -20000)

    var state: AiState!

    init(_ options: Options) {
        self.options = options
        self.scheme = FileScheme(options)
        super.init()
        let settings = collector.loadSettings()
        let cached = collector.loadCachedProviders(enabled: settings.enabled)
        self.state = AiState(
            providers: cached.providers,
            settings: settings,
            refreshing: false,
            lastRefreshAt: cached.lastRefreshAt
        )
    }

    func makeWebView(_ view: String) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(scheme, forURLScheme: FileScheme.name)
        config.userContentController.add(Relay { [weak self] in self?.received($0) }, name: "aibar")
        if view == "bar" {
            config.preferences.inactiveSchedulingPolicy = .none
        }
        let web = WKWebView(frame: .zero, configuration: config)
        web.setValue(false, forKey: "drawsBackground")
        web.underPageBackgroundColor = .clear
        web.navigationDelegate = self
        web.load(URLRequest(url: URL(string: "\(FileScheme.name)://app/ai-bar.html?view=\(view)")!))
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
        item.autosaveName = "aibar"
        guard let button = item.button else { return }
        bar = makeWebView("bar")
        barWindow = NSWindow(contentRect: NSRect(origin: barHome, size: NSSize(width: 900, height: 22)),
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

        triggerRefresh()
        startTimers()
    }

    func startTimers() {
        if refreshTimer == nil {
            let rt = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
                self?.triggerRefresh()
            }
            rt.tolerance = 15
            refreshTimer = rt
        }
        if minuteTimer == nil {
            let mt = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
                guard let self else { return }
                if self.panelView == nil && !self.state.settings.showReset { return }
                self.pushState()
            }
            mt.tolerance = 5
            minuteTimer = mt
        }
    }

    func stopTimers() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        minuteTimer?.invalidate()
        minuteTimer = nil
    }

    @objc func screensDidSleep() {
        stopTimers()
    }

    @objc func screensDidWake() {
        startTimers()
        if lastRefreshDate == nil || Date().timeIntervalSince(lastRefreshDate!) > 180 {
            triggerRefresh()
        } else if panelView != nil || state.settings.showReset {
            pushState()
        }
    }

    @objc func sendBarHome() {
        if barWindow.frame.origin != barHome { barWindow.setFrameOrigin(barHome) }
    }

    func sendTone(_ button: NSStatusBarButton, force: Bool = false) {
        let tone = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? "dark" : "light"
        guard force || tone != lastTone else { return }
        lastTone = tone
        bar.evaluateJavaScript("window.aiTone?.('\(tone)')")
    }

    func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) {
        if web === bar, let button = item.button { sendTone(button, force: true) }
        pushState(to: web)
    }

    private func encodeStateJS() -> String? {
        guard let data = try? JSONEncoder().encode(state),
              let json = String(data: data, encoding: .utf8) else { return nil }
        return "window.aiRender?.(\(json))"
    }

    func pushBar() {
        barPushTask?.cancel()
        barPushTask = nil
        guard let bar, let js = encodeStateJS() else { return }
        bar.evaluateJavaScript(js)
    }

    func schedulePushBar(delay: TimeInterval = 0.12) {
        barPushTask?.cancel()
        let task = DispatchWorkItem { [weak self] in
            self?.pushBar()
        }
        barPushTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: task)
    }

    func pushPanel() {
        guard let panelView, let js = encodeStateJS() else { return }
        panelView.evaluateJavaScript(js)
    }

    func pushState(to target: WKWebView? = nil) {
        guard let js = encodeStateJS() else { return }
        if let target {
            target.evaluateJavaScript(js)
            return
        }
        barPushTask?.cancel()
        barPushTask = nil
        bar?.evaluateJavaScript(js)
        panelView?.evaluateJavaScript(js)
    }

    func triggerRefresh() {
        let enabled = state.settings.enabled
        state.refreshing = true
        pushPanel()
        schedulePushBar()
        collector.refreshAll(
            existing: state.providers,
            enabled: enabled,
            onPartial: { [weak self] updated in
                guard let self else { return }
                if let idx = self.state.providers.firstIndex(where: { $0.id == updated.id }) {
                    self.state.providers[idx] = updated
                }
                self.pushPanel()
                self.schedulePushBar()
            },
            onComplete: { [weak self] ts, rerun in
                guard let self else { return }
                self.state.refreshing = false
                self.state.lastRefreshAt = ts
                self.lastRefreshDate = Date()
                self.collector.saveCache(providers: self.state.providers, lastRefreshAt: ts)
                self.pushState()
                if rerun {
                    self.triggerRefresh()
                }
            }
        )
    }

    func snapBar() {
        guard !snapping else { snapAgain = true; return }
        snapping = true
        snapAgain = false
        let height = bar.bounds.height > 0 ? bar.bounds.height : 22
        let config = WKSnapshotConfiguration()
        config.rect = NSRect(x: 0, y: 0, width: barWidth, height: height)
        config.snapshotWidth = NSNumber(value: Double(barWidth))
        bar.takeSnapshot(with: config) { [weak self] image, _ in
            guard let self else { return }
            self.snapping = false
            if let image {
                image.size = NSSize(width: self.barWidth, height: height)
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
            menu.addItem(withTitle: "새로고침", action: #selector(refreshNow), keyEquivalent: "r").target = self
            menu.addItem(.separator())
            menu.addItem(withTitle: "종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            item.menu = menu
            item.button?.performClick(nil)
            item.menu = nil
            return
        }
        if panel?.isVisible == true { hidePanel() } else { showPanel() }
    }

    @objc func refreshNow() {
        triggerRefresh()
    }

    func showPanel() {
        panelUnloadTask?.cancel()
        panelUnloadTask = nil
        if panel == nil {
            let web = makeWebView("panel")
            let made = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 356, height: 460),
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
        pushState(to: panelView)
        panel.orderFrontRegardless()
        panel.makeKey()
        watchOutside()
        if let last = lastRefreshDate, Date().timeIntervalSince(last) > 180 {
            triggerRefresh()
        }
    }

    func hidePanel() {
        panel?.orderOut(nil)
        item.button?.highlight(false)
        if let outsideClicks { NSEvent.removeMonitor(outsideClicks) }
        outsideClicks = nil
        panelUnloadTask?.cancel()
        let task = DispatchWorkItem { [weak self] in
            guard let self, self.panel?.isVisible != true, !self.pinned else { return }
            if let web = self.panelView {
                self.ready.remove(ObjectIdentifier(web))
                web.configuration.userContentController.removeScriptMessageHandler(forName: "aibar")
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

    func place(_ panel: NSPanel, size: NSSize) {
        let click = clickPoint ?? NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(click, $0.frame, false) }) ?? NSScreen.main else { return }
        let bounds = screen.visibleFrame
        let right: CGFloat
        if let anchorRight {
            right = anchorRight
        } else {
            let wanted = click.x + size.width / 2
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
            if web === bar, let button = item.button { sendTone(button, force: true) }
            pushState(to: web)
        case "barChanged":
            let width = max(24, ceil(number("width")))
            barWidth = width
            snapTask?.cancel()
            let task = DispatchWorkItem { [weak self] in self?.snapBar() }
            snapTask = task
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04, execute: task)
        case "panelSize":
            guard let panel else { return }
            let w = max(320, ceil(number("width")))
            let h = max(180, ceil(number("height")))
            place(panel, size: NSSize(width: w, height: h))
        case "updateSettings":
            var shouldRefresh = false
            if let style = body["style"] as? String { state.settings.style = style }
            if let showReset = body["showReset"] as? Bool { state.settings.showReset = showReset }
            if let showUsed = body["showUsed"] as? Bool { state.settings.showUsed = showUsed }
            if let providerId = body["toggleProvider"] as? String,
               let on = body["on"] as? Bool {
                let wasOn = state.settings.enabled[providerId] ?? (providerId != "kiro")
                state.settings.enabled[providerId] = on
                if let idx = state.providers.firstIndex(where: { $0.id == providerId }) {
                    if !on {
                        state.providers[idx].error = nil
                        state.providers[idx].loading = false
                    } else if !wasOn {
                        if state.providers[idx].h5 == nil && state.providers[idx].d7 == nil {
                            state.providers[idx].loading = true
                        }
                        shouldRefresh = true
                    }
                }
            }
            collector.saveSettings(state.settings)
            pushState()
            if shouldRefresh {
                triggerRefresh()
            }
        case "refresh":
            triggerRefresh()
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
        default:
            break
        }
    }
}

UserDefaults.standard.register(defaults: ["NSStatusItem Preferred Position aibar": 460])
let app = NSApplication.shared
let controller = Controller(Options(CommandLine.arguments))
app.delegate = controller
app.setActivationPolicy(.accessory)
app.run()
