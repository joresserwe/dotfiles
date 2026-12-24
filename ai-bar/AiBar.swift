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
    private let workQueue = DispatchQueue(label: "com.dotfiles.ai-bar.collector", qos: .utility)
    private let ioQueue = DispatchQueue(label: "com.dotfiles.ai-bar.io", qos: .utility)
    private let lock = NSLock()
    private let formatterLock = NSLock()
    private let isoFormatter = ISO8601DateFormatter()
    private let isoFractionalFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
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
        let url = settingsURL
        ioQueue.async {
            if let data = try? JSONEncoder().encode(settings) {
                try? data.write(to: url, options: .atomic)
            }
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
        let url = cacheURL
        ioQueue.async {
            if let data = try? JSONEncoder().encode(payload) {
                try? data.write(to: url, options: .atomic)
            }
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

    func isoString(from date: Date = Date()) -> String {
        formatterLock.lock()
        defer { formatterLock.unlock() }
        return isoFormatter.string(from: date)
    }

    func isoDate(from string: String) -> Date? {
        formatterLock.lock()
        defer { formatterLock.unlock() }
        return isoFormatter.date(from: string) ?? isoFractionalFormatter.date(from: string)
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

    static let maxAge: TimeInterval = 1800

    // Every query starts a full CLI, so timed refreshes skip providers that cannot have changed on this machine.
    func isDue(_ quota: ProviderQuota, now: Date = Date()) -> Bool {
        guard quota.error == nil, let at = quota.updatedAt.flatMap({ isoDate(from: $0) }) else { return true }
        if now.timeIntervalSince(at) >= Self.maxAge { return true }
        let resets = [quota.h5, quota.d7].compactMap { $0?.resetsAt }.compactMap { isoDate(from: $0) }
        if resets.contains(where: { at < $0 && $0 <= now }) { return true }
        switch quota.id {
        case "claude": return false
        case "antigravity": return antigravityActivity().map { $0 > at } ?? true
        default: return true
        }
    }

    private func antigravityActivity() -> Date? {
        let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/antigravity-cli")
        return ["conversations", "conversation_summaries.db", "conversation_summaries.db-wal"]
            .compactMap { modified(root.appendingPathComponent($0)) }.max()
    }

    private func modified(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    // claude/statusline.sh writes "5h% 5h-reset 7d% 7d-reset" with epoch-second resets and "-" for a missing window.
    func claudeSnapshot(newerThan previous: ProviderQuota) -> ProviderQuota? {
        let url = cacheURL.deletingLastPathComponent().appendingPathComponent("claude-limits")
        guard let at = modified(url), let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        if let last = previous.updatedAt.flatMap({ isoDate(from: $0) }), at.timeIntervalSince(last) < 1 { return nil }
        let fields = text.split(whereSeparator: \.isWhitespace).map { Double($0) }
        guard fields.count == 4 else { return nil }
        func window(_ index: Int, minutes: Int, old: WindowQuota?) -> WindowQuota? {
            guard var used = fields[index], let reset = fields[index + 1], reset > Date().timeIntervalSince1970 else { return nil }
            if let old, let oldReset = old.resetsAt.flatMap({ isoDate(from: $0) }), abs(oldReset.timeIntervalSince1970 - reset) <= 60 {
                used = max(used, old.usedPercent)
            }
            return WindowQuota(usedPercent: max(0, min(100, used)), resetsAt: isoString(from: Date(timeIntervalSince1970: reset)), windowMinutes: minutes)
        }
        let h5 = window(0, minutes: 300, old: previous.h5), d7 = window(2, minutes: 10080, old: previous.d7)
        guard h5 != nil || d7 != nil else { return nil }
        var next = previous
        next.h5 = h5 ?? previous.h5
        next.d7 = d7 ?? previous.d7
        next.updatedAt = isoString(from: at)
        next.error = nil
        next.loading = false
        return next
    }

    func refreshAll(
        existing: [ProviderQuota],
        enabled: [String: Bool],
        only: Set<String>?,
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
        let activeSpecs = Self.providerOrder.filter { (enabled[$0.id] ?? $0.defaultEnabled) && only?.contains($0.id) != false }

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

        workQueue.async { [weak self] in
            guard let self else { return }
            let binary = self.resolveBinary()
            for spec in activeSpecs {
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

            self.lock.lock()
            let rerun = self.pendingRefresh
            self.isFetching = false
            self.pendingRefresh = false
            self.lock.unlock()
            let ts = self.isoString()
            DispatchQueue.main.async {
                onComplete(ts, rerun)
            }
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

enum SvgIcons {
    private static let antigravityD = "M8 1.4C10.5 4.2 12.8 8.7 14 14.3c-1.8-.8-3.2-2-4.4-3.5-.9-1.1-2.3-1.1-3.2 0-1.2 1.5-2.6 2.7-4.4 3.5C3.2 8.7 5.5 4.2 8 1.4Z"
    private static let claudeD = "m4.7144 15.9555 4.7174-2.6471.079-.2307-.079-.1275h-.2307l-.7893-.0486-2.6956-.0729-2.3375-.0971-2.2646-.1214-.5707-.1215-.5343-.7042.0546-.3522.4797-.3218.686.0608 1.5179.1032 2.2767.1578 1.6514.0972 2.4468.255h.3886l.0546-.1579-.1336-.0971-.1032-.0972L6.973 9.8356l-2.55-1.6879-1.3356-.9714-.7225-.4918-.3643-.4614-.1578-1.0078.6557-.7225.8803.0607.2246.0607.8925.686 1.9064 1.4754 2.4893 1.8336.3643.3035.1457-.1032.0182-.0728-.164-.2733-1.3539-2.4467-1.445-2.4893-.6435-1.032-.17-.6194c-.0607-.255-.1032-.4674-.1032-.7285L6.287.1335 6.6997 0l.9957.1336.419.3642.6192 1.4147 1.0018 2.2282 1.5543 3.0296.4553.8985.2429.8318.091.255h.1579v-.1457l.1275-1.706.2368-2.0947.2307-2.6957.0789-.7589.3764-.9107.7468-.4918.5828.2793.4797.686-.0668.4433-.2853 1.8517-.5586 2.9021-.3643 1.9429h.2125l.2429-.2429.9835-1.3053 1.6514-2.0643.7286-.8196.85-.9046.5464-.4311h1.0321l.759 1.1293-.34 1.1657-1.0625 1.3478-.8804 1.1414-1.2628 1.7-.7893 1.36.0729.1093.1882-.0183 2.8535-.607 1.5421-.2794 1.8396-.3157.8318.3886.091.3946-.3278.8075-1.967.4857-2.3072.4614-3.4364.8136-.0425.0304.0486.0607 1.5482.1457.6618.0364h1.621l3.0175.2247.7892.522.4736.6376-.079.4857-1.2142.6193-1.6393-.3886-3.825-.9107-1.3113-.3279h-.1822v.1093l1.0929 1.0686 2.0035 1.8092 2.5075 2.3314.1275.5768-.3218.4554-.34-.0486-2.2039-1.6575-.85-.7468-1.9246-1.621h-.1275v.17l.4432.6496 2.3436 3.5214.1214 1.0807-.17.3521-.6071.2125-.6679-.1214-1.3721-1.9246L14.38 17.959l-1.1414-1.9428-.1397.079-.674 7.2552-.3156.3703-.7286.2793-.6071-.4614-.3218-.7468.3218-1.4753.3886-1.9246.3157-1.53.2853-1.9004.17-.6314-.0121-.0425-.1397.0182-1.4328 1.9672-2.1796 2.9446-1.7243 1.8456-.4128.164-.7164-.3704.0667-.6618.4008-.5889 2.386-3.0357 1.4389-1.882.929-1.0868-.0062-.1579h-.0546l-6.3385 4.1164-1.1293.1457-.4857-.4554.0608-.7467.2307-.2429 1.9064-1.3114Z"
    private static let kiroD = "M6.23 18.27C3.87 23.49 8.9 24.81 12.6 21.75C13.69 25.18 17.77 22.62 19.24 19.96C22.47 14.1 21.16 8.13 20.83 6.9C18.54 -1.5 7.06 -1.51 5.09 6.94C4.63 8.42 4.62 10.11 4.36 11.85C4.24 12.74 4.14 13.3 3.8 14.22C3.6 14.76 3.34 15.23 2.91 16.03C2.25 17.27 2.53 19.65 5.92 18.41L6.24 18.27H6.23Z"
    private static let codexD = "M22.2819 9.8211a5.9847 5.9847 0 0 0-.5157-4.9108 6.0462 6.0462 0 0 0-6.5098-2.9A6.0651 6.0651 0 0 0 4.9807 4.1818a5.9847 5.9847 0 0 0-3.9977 2.9 6.0462 6.0462 0 0 0 .7427 7.0966 5.98 5.98 0 0 0 .511 4.9107 6.051 6.051 0 0 0 6.5146 2.9001A5.9847 5.9847 0 0 0 13.2599 24a6.0557 6.0557 0 0 0 5.7718-4.2058 5.9894 5.9894 0 0 0 3.9977-2.9001 6.0557 6.0557 0 0 0-.7475-7.0729zm-9.022 12.6081a4.4755 4.4755 0 0 1-2.8764-1.0408l.1419-.0804 4.7783-2.7582a.7948.7948 0 0 0 .3927-.6813v-6.7369l2.02 1.1686a.071.071 0 0 1 .038.052v5.5826a4.504 4.504 0 0 1-4.4945 4.4944zm-9.6607-4.1254a4.4708 4.4708 0 0 1-.5346-3.0137l.142.0852 4.783 2.7582a.7712.7712 0 0 0 .7806 0l5.8428-3.3685v2.3324a.0804.0804 0 0 1-.0332.0615L9.74 19.9502a4.4992 4.4992 0 0 1-6.1408-1.6464zM2.3408 7.8956a4.485 4.485 0 0 1 2.3655-1.9728V11.6a.7664.7664 0 0 0 .3879.6765l5.8144 3.3543-2.0201 1.1685a.0757.0757 0 0 1-.071 0l-4.8303-2.7865A4.504 4.504 0 0 1 2.3408 7.872zm16.5963 3.8558L13.1038 8.364 15.1192 7.2a.0757.0757 0 0 1 .071 0l4.8303 2.7913a4.4944 4.4944 0 0 1-.6765 8.1042v-5.6772a.79.79 0 0 0-.407-.667zm2.0107-3.0231l-.142-.0852-4.7735-2.7818a.7759.7759 0 0 0-.7854 0L9.409 9.2297V6.8974a.0662.0662 0 0 1 .0284-.0615l4.8303-2.7866a4.4992 4.4992 0 0 1 6.6802 4.66zM8.3065 12.863l-2.02-1.1638a.0804.0804 0 0 1-.038-.0567V6.0742a4.4992 4.4992 0 0 1 7.3757-3.4537l-.142.0805L8.704 5.459a.7948.7948 0 0 0-.3927.6813zm1.0976-2.3654l2.602-1.4998 2.6069 1.4998v2.9994l-2.5974 1.4997-2.6067-1.4997Z"

    static let cached: [String: (path: CGPath, viewBox: CGFloat)] = [
        "antigravity": (parse(antigravityD), 16),
        "claude": (parse(claudeD), 24),
        "kiro": (parse(kiroD), 24),
        "codex": (parse(codexD), 24),
    ]
    private static let kiroEyeColor = NSColor(srgbRed: 20 / 255, green: 17 / 255, blue: 26 / 255, alpha: 1)

    static func draw(_ id: String, in rect: CGRect, color: NSColor, ctx: CGContext) {
        let entry = cached[id] ?? cached["codex"]!
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.minY)
        let scale = rect.width / entry.viewBox
        ctx.scaleBy(x: scale, y: scale)
        ctx.addPath(entry.path)
        ctx.setFillColor(color.cgColor)
        ctx.fillPath()
        if id == "kiro" {
            ctx.setFillColor(kiroEyeColor.cgColor)
            ctx.fillEllipse(in: CGRect(x: 13.08 - 1.44, y: 8.74 - 2.3, width: 2.88, height: 4.6))
            ctx.fillEllipse(in: CGRect(x: 16.96 - 1.44, y: 8.74 - 2.3, width: 2.88, height: 4.6))
        }
        ctx.restoreGState()
    }

    private static func parse(_ d: String) -> CGPath {
        let chars = Array(d.utf8)
        let n = chars.count
        var i = 0

        func skipSep() {
            while i < n && (chars[i] == 32 || chars[i] == 44 || chars[i] == 10 || chars[i] == 13 || chars[i] == 9) {
                i += 1
            }
        }

        func isCmd(_ b: UInt8) -> Bool {
            (b >= 65 && b <= 90 || b >= 97 && b <= 122) && b != 69 && b != 101
        }

        func readFlag() -> Bool? {
            skipSep()
            guard i < n else { return nil }
            let b = chars[i]
            if b == 48 || b == 49 {
                i += 1
                return b == 49
            }
            return nil
        }

        func readNum() -> CGFloat? {
            skipSep()
            guard i < n, !isCmd(chars[i]) else { return nil }
            let start = i
            if chars[i] == 43 || chars[i] == 45 { i += 1 }
            var hasDigits = false
            while i < n && chars[i] >= 48 && chars[i] <= 57 { i += 1; hasDigits = true }
            if i < n && chars[i] == 46 {
                i += 1
                while i < n && chars[i] >= 48 && chars[i] <= 57 { i += 1; hasDigits = true }
            }
            guard hasDigits else { i = start; return nil }
            if i < n && (chars[i] == 69 || chars[i] == 101) {
                let expStart = i
                i += 1
                if i < n && (chars[i] == 43 || chars[i] == 45) { i += 1 }
                var expDigits = false
                while i < n && chars[i] >= 48 && chars[i] <= 57 { i += 1; expDigits = true }
                if !expDigits { i = expStart }
            }
            let str = String(decoding: chars[start..<i], as: UTF8.self)
            return Double(str).map { CGFloat($0) }
        }

        let path = CGMutablePath()
        var cur = CGPoint.zero
        var subStart = CGPoint.zero
        var cmd: UInt8 = 0

        while true {
            skipSep()
            if i >= n { break }
            if isCmd(chars[i]) {
                cmd = chars[i]
                i += 1
            } else if cmd == 0 {
                break
            }

            switch cmd {
            case UInt8(ascii: "M"), UInt8(ascii: "m"):
                guard let x = readNum(), let y = readNum() else { break }
                let rel = cmd == UInt8(ascii: "m")
                let pt = rel ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
                path.move(to: pt)
                cur = pt
                subStart = pt
                cmd = rel ? UInt8(ascii: "l") : UInt8(ascii: "L")
            case UInt8(ascii: "L"), UInt8(ascii: "l"):
                guard let x = readNum(), let y = readNum() else { break }
                let pt = cmd == UInt8(ascii: "l") ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
                path.addLine(to: pt)
                cur = pt
            case UInt8(ascii: "H"), UInt8(ascii: "h"):
                guard let x = readNum() else { break }
                let pt = CGPoint(x: cmd == UInt8(ascii: "h") ? cur.x + x : x, y: cur.y)
                path.addLine(to: pt)
                cur = pt
            case UInt8(ascii: "V"), UInt8(ascii: "v"):
                guard let y = readNum() else { break }
                let pt = CGPoint(x: cur.x, y: cmd == UInt8(ascii: "v") ? cur.y + y : y)
                path.addLine(to: pt)
                cur = pt
            case UInt8(ascii: "C"), UInt8(ascii: "c"):
                guard let x1 = readNum(), let y1 = readNum(),
                      let x2 = readNum(), let y2 = readNum(),
                      let x = readNum(), let y = readNum() else { break }
                let rel = cmd == UInt8(ascii: "c")
                let c1 = rel ? CGPoint(x: cur.x + x1, y: cur.y + y1) : CGPoint(x: x1, y: y1)
                let c2 = rel ? CGPoint(x: cur.x + x2, y: cur.y + y2) : CGPoint(x: x2, y: y2)
                let pt = rel ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
                path.addCurve(to: pt, control1: c1, control2: c2)
                cur = pt
            case UInt8(ascii: "A"), UInt8(ascii: "a"):
                guard let rx = readNum(), let ry = readNum(),
                      let rot = readNum(),
                      let large = readFlag(), let sweep = readFlag(),
                      let x = readNum(), let y = readNum() else { break }
                let pt = cmd == UInt8(ascii: "a") ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
                addArc(to: path, from: cur, end: pt, rx: abs(rx), ry: abs(ry), rotDeg: rot, large: large, sweep: sweep)
                cur = pt
            case UInt8(ascii: "Z"), UInt8(ascii: "z"):
                path.closeSubpath()
                cur = subStart
                cmd = 0
            default:
                cmd = 0
            }
        }
        return path
    }

    private static func addArc(
        to path: CGMutablePath, from p1: CGPoint, end p2: CGPoint,
        rx inRx: CGFloat, ry inRy: CGFloat, rotDeg: CGFloat, large: Bool, sweep: Bool
    ) {
        if p1 == p2 { return }
        if inRx == 0 || inRy == 0 {
            path.addLine(to: p2)
            return
        }
        var rx = Double(inRx), ry = Double(inRy)
        let phi = Double(rotDeg) * .pi / 180.0
        let cosPhi = cos(phi), sinPhi = sin(phi)
        let dx2 = Double(p1.x - p2.x) / 2.0
        let dy2 = Double(p1.y - p2.y) / 2.0
        let x1p = cosPhi * dx2 + sinPhi * dy2
        let y1p = -sinPhi * dx2 + cosPhi * dy2

        let rxSq = rx * rx, rySq = ry * ry
        let x1pSq = x1p * x1p, y1pSq = y1p * y1p
        let lambda = x1pSq / rxSq + y1pSq / rySq
        if lambda > 1 {
            let s = sqrt(lambda)
            rx *= s
            ry *= s
        }
        let rx2 = rx * rx, ry2 = ry * ry
        let num = max(0, rx2 * ry2 - rx2 * y1pSq - ry2 * x1pSq)
        let den = rx2 * y1pSq + ry2 * x1pSq
        let coef = (large == sweep ? -1.0 : 1.0) * sqrt(den > 0 ? num / den : 0)
        let cxp = coef * (rx * y1p / ry)
        let cyp = coef * (-ry * x1p / rx)

        let cx = cosPhi * cxp - sinPhi * cyp + Double(p1.x + p2.x) / 2.0
        let cy = sinPhi * cxp + cosPhi * cyp + Double(p1.y + p2.y) / 2.0

        func vecAngle(_ ux: Double, _ uy: Double, _ vx: Double, _ vy: Double) -> Double {
            let dot = ux * vx + uy * vy
            let len = sqrt((ux * ux + uy * uy) * (vx * vx + vy * vy))
            let a = acos(max(-1, min(1, len > 0 ? dot / len : 1)))
            return (ux * vy - uy * vx) < 0 ? -a : a
        }

        let ux = (x1p - cxp) / rx, uy = (y1p - cyp) / ry
        let vx = (-x1p - cxp) / rx, vy = (-y1p - cyp) / ry
        let theta1 = vecAngle(1, 0, ux, uy)
        var dtheta = vecAngle(ux, uy, vx, vy)
        if !sweep && dtheta > 0 { dtheta -= 2 * .pi }
        if sweep && dtheta < 0 { dtheta += 2 * .pi }

        let segs = max(1, Int(ceil(abs(dtheta) / (.pi / 2.0))))
        let dt = dtheta / Double(segs)
        let alpha = 4.0 / 3.0 * tan(dt / 4.0)

        func point(_ t: Double) -> (Double, Double, Double, Double) {
            let ct = cos(t), st = sin(t)
            let x = cx + rx * (cosPhi * ct - sinPhi * st)
            let y = cy + ry * (sinPhi * ct + cosPhi * st)
            let dx = rx * (-cosPhi * st - sinPhi * ct)
            let dy = ry * (-sinPhi * st + cosPhi * ct)
            return (x, y, dx, dy)
        }

        var prev = point(theta1)
        for s in 1...segs {
            let next = point(theta1 + Double(s) * dt)
            let c1 = CGPoint(x: prev.0 + alpha * prev.2, y: prev.1 + alpha * prev.3)
            let c2 = CGPoint(x: next.0 - alpha * next.2, y: next.1 - alpha * next.3)
            path.addCurve(to: CGPoint(x: next.0, y: next.1), control1: c1, control2: c2)
            prev = next
        }
    }
}

enum AiBarRenderer {
    enum Severity: Int, Equatable {
        case normal = 0
        case warm = 1
        case hot = 2
    }

    struct WindowView: Equatable {
        let isD7: Bool
        let tag: String
        let usedPercent: Int
        let fillPercent: Double
        let displayText: String
        let resetText: String
        let severity: Severity
        let isDim: Bool
    }

    struct ItemView: Equatable {
        let id: String
        let loading: Bool
        let mainText: String
        let mainReset: String
        let mainSeverity: Severity
        let h5Pct: Double?
        let d7Pct: Double?
        let rows: [WindowView]
    }

    struct BarModel: Equatable {
        let isDark: Bool
        let style: String
        let showReset: Bool
        let items: [ItemView]
    }

    private static let brandColors: [String: NSColor] = [
        "antigravity": NSColor(srgbRed: 96 / 255, green: 165 / 255, blue: 250 / 255, alpha: 1),
        "claude": NSColor(srgbRed: 245 / 255, green: 158 / 255, blue: 107 / 255, alpha: 1),
        "codex": NSColor(srgbRed: 74 / 255, green: 222 / 255, blue: 128 / 255, alpha: 1),
        "kiro": NSColor(srgbRed: 192 / 255, green: 132 / 255, blue: 252 / 255, alpha: 1),
    ]

    private static let warnColor = NSColor(srgbRed: 251 / 255, green: 191 / 255, blue: 36 / 255, alpha: 1)
    private static let dangerColor = NSColor(srgbRed: 248 / 255, green: 113 / 255, blue: 113 / 255, alpha: 1)
    private static let darkWarmFill = NSColor(srgbRed: 229 / 255, green: 169 / 255, blue: 76 / 255, alpha: 1)
    private static let darkHotFill = NSColor(srgbRed: 230 / 255, green: 103 / 255, blue: 103 / 255, alpha: 1)
    private static let lightWarmFill = NSColor(srgbRed: 217 / 255, green: 130 / 255, blue: 43 / 255, alpha: 1)
    private static let lightHotFill = NSColor(srgbRed: 224 / 255, green: 53 / 255, blue: 43 / 255, alpha: 1)

    private static let fontEmpty = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
    private static let fontTag = NSFont.monospacedDigitSystemFont(ofSize: 6.5, weight: .semibold)
    private static let fontPillPct = NSFont.monospacedDigitSystemFont(ofSize: 8.0, weight: .bold)
    private static let fontPillSinglePct = NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .bold)
    private static let fontRst7 = NSFont.monospacedDigitSystemFont(ofSize: 7.0, weight: .medium)
    private static let fontRingPct = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .bold)
    private static let fontDualH5 = NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .bold)
    private static let fontDualD7 = NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .semibold)
    private static let fontDualDim = NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .medium)
    private static let fontMiniPct = NSFont.monospacedDigitSystemFont(ofSize: 10.0, weight: .bold)
    private static let fontMiniRst = NSFont.monospacedDigitSystemFont(ofSize: 7.5, weight: .medium)

    static func makeModel(state: AiState, isDark: Bool, collector: UsageCollector) -> BarModel {
        let settings = state.settings
        let active = state.providers.filter { p in
            settings.enabled[p.id] ?? (p.id != "kiro")
        }

        func sev(_ win: WindowQuota?) -> Severity {
            guard let win else { return .normal }
            if win.usedPercent >= 85 { return .hot }
            if win.usedPercent >= 60 { return .warm }
            return .normal
        }

        func disp(_ win: WindowQuota?) -> Int? {
            guard let win else { return nil }
            let used = max(0, min(100, Int(win.usedPercent.rounded())))
            return settings.showUsed ? used : 100 - used
        }

        func shortReset(_ iso: String?) -> String {
            guard settings.showReset, let iso, !iso.isEmpty, let date = collector.isoDate(from: iso) else { return "" }
            let diffSec = Int(floor(date.timeIntervalSinceNow))
            if diffSec <= 0 { return "곧" }
            let mins = Int(ceil(Double(diffSec) / 60.0))
            if mins < 60 { return "\(mins)m" }
            let hours = mins / 60
            if hours < 24 { return "\(hours)h" }
            let days = hours / 24
            let remH = hours % 24
            return remH > 0 ? "\(days)d\(remH)h" : "\(days)d"
        }

        let items = active.map { p -> ItemView in
            let main: WindowQuota?
            if let h5 = p.h5, let d7 = p.d7 {
                main = d7.usedPercent >= h5.usedPercent ? d7 : h5
            } else {
                main = p.h5 ?? p.d7
            }
            let mainPct = disp(main)
            let mainText = mainPct.map { "\($0)%" } ?? (p.loading ? "…" : "–")
            let mainReset = main.map { shortReset($0.resetsAt) } ?? ""
            let d7Monthly = p.id == "kiro" || ((p.d7?.windowMinutes ?? 0) >= 28 * 1440)
            let d7Tag = d7Monthly ? "1M" : "1w"

            var rows: [WindowView] = []
            if let h5 = p.h5, let val = disp(h5) {
                let fill = max(h5.usedPercent > 0 ? 4.0 : 0.0, min(100.0, h5.usedPercent))
                rows.append(WindowView(isD7: false, tag: "5h", usedPercent: Int(h5.usedPercent.rounded()),
                                       fillPercent: fill, displayText: "\(val)%", resetText: shortReset(h5.resetsAt),
                                       severity: sev(h5), isDim: false))
            }
            if let d7 = p.d7, let val = disp(d7) {
                let fill = max(d7.usedPercent > 0 ? 4.0 : 0.0, min(100.0, d7.usedPercent))
                rows.append(WindowView(isD7: true, tag: d7Tag, usedPercent: Int(d7.usedPercent.rounded()),
                                       fillPercent: fill, displayText: "\(val)%", resetText: shortReset(d7.resetsAt),
                                       severity: sev(d7), isDim: false))
            }

            return ItemView(
                id: p.id,
                loading: p.loading,
                mainText: mainText,
                mainReset: mainReset,
                mainSeverity: sev(main),
                h5Pct: p.h5.map { max(0, min(100, $0.usedPercent)) },
                d7Pct: p.d7.map { max(0, min(100, $0.usedPercent)) },
                rows: rows
            )
        }

        return BarModel(isDark: isDark, style: settings.style, showReset: settings.showReset, items: items)
    }

    static func render(_ model: BarModel) -> NSImage {
        let isDark = model.isDark
        let fg = isDark ? NSColor(white: 1, alpha: 0.95) : NSColor(white: 0, alpha: 0.88)
        let fgMid = isDark ? NSColor(white: 1, alpha: 0.72) : NSColor(white: 0, alpha: 0.60)
        let fgDim = isDark ? NSColor(white: 1, alpha: 0.50) : NSColor(white: 0, alpha: 0.45)
        let ringTrack = isDark ? NSColor(white: 1, alpha: 0.18) : NSColor(white: 0, alpha: 0.16)
        let pillRstColor = isDark ? NSColor(white: 1, alpha: 0.85) : NSColor(white: 0, alpha: 0.68)

        let pillShadow: NSShadow? = {
            guard isDark else { return nil }
            let s = NSShadow()
            s.shadowOffset = NSSize(width: 0, height: -0.5)
            s.shadowBlurRadius = 1.5
            s.shadowColor = NSColor(white: 0, alpha: 0.75)
            return s
        }()

        let hotPillShadow: NSShadow = {
            let s = NSShadow()
            s.shadowOffset = NSSize(width: 0, height: -0.5)
            s.shadowBlurRadius = 1.5
            s.shadowColor = NSColor(white: 0, alpha: 0.45)
            return s
        }()

        func attr(_ text: String, _ font: NSFont, _ color: NSColor, shadow: NSShadow? = nil) -> NSAttributedString {
            var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            if let shadow { attrs[.shadow] = shadow }
            return NSAttributedString(string: text, attributes: attrs)
        }

        func sevTextColor(_ s: Severity, defaultColor: NSColor) -> NSColor {
            switch s {
            case .hot: return dangerColor
            case .warm: return warnColor
            case .normal: return defaultColor
            }
        }

        let barH: CGFloat = 22
        let padX: CGFloat = 6
        let itemGap: CGFloat = 5

        if model.items.isEmpty {
            let label = attr("AI", fontEmpty, fgMid)
            let lSize = label.size()
            let width = ceil(padX * 2 + 4 * 2 + 5 + 4 + lSize.width)
            return NSImage(size: NSSize(width: width, height: barH), flipped: true) { _ in
                let dotRect = NSRect(x: padX + 4, y: (barH - 5) / 2, width: 5, height: 5)
                let dotPath = NSBezierPath(ovalIn: dotRect)
                (brandColors["antigravity"]!).setFill()
                dotPath.fill()
                label.draw(at: NSPoint(x: dotRect.maxX + 4, y: (barH - lSize.height) / 2))
                return true
            }
        }

        var drawBlocks: [(CGFloat, CGContext) -> Void] = []
        var itemWidths: [CGFloat] = []

        for item in model.items {
            let brand = brandColors[item.id] ?? brandColors["antigravity"]!

            switch model.style {
            case "rings":
                let pctStr = attr(item.mainText, fontRingPct, sevTextColor(item.mainSeverity, defaultColor: fg))
                let pctSize = pctStr.size()
                let rstStr = model.showReset ? attr(item.mainReset, fontRst7, fgMid) : nil
                let rstSize = rstStr?.size() ?? .zero
                let metaW = max(26, ceil(max(pctSize.width, rstSize.width)))
                let itemW: CGFloat = 19 + 2 + metaW
                itemWidths.append(itemW)
                drawBlocks.append { left, ctx in
                    let center = NSPoint(x: left + 9.5, y: barH / 2)
                    let scale: CGFloat = 19.0 / 20.0
                    if let h5 = item.h5Pct, let d7 = item.d7Pct {
                        let rOut = 8.1 * scale
                        let wOut = 1.8 * scale
                        let baseOut = NSBezierPath()
                        baseOut.appendArc(withCenter: center, radius: rOut, startAngle: 0, endAngle: 360)
                        baseOut.lineWidth = wOut
                        ringTrack.setStroke()
                        baseOut.stroke()
                        if h5 > 0 {
                            let arcOut = NSBezierPath()
                            arcOut.appendArc(withCenter: center, radius: rOut, startAngle: -90,
                                             endAngle: -90 + 360 * CGFloat(h5 / 100.0), clockwise: false)
                            arcOut.lineWidth = wOut
                            arcOut.lineCapStyle = .round
                            brand.setStroke()
                            arcOut.stroke()
                        }
                        let rIn = 5.9 * scale
                        let wIn = 1.5 * scale
                        let baseIn = NSBezierPath()
                        baseIn.appendArc(withCenter: center, radius: rIn, startAngle: 0, endAngle: 360)
                        baseIn.lineWidth = wIn
                        ringTrack.setStroke()
                        baseIn.stroke()
                        if d7 > 0 {
                            let arcIn = NSBezierPath()
                            arcIn.appendArc(withCenter: center, radius: rIn, startAngle: -90,
                                            endAngle: -90 + 360 * CGFloat(d7 / 100.0), clockwise: false)
                            arcIn.lineWidth = wIn
                            arcIn.lineCapStyle = .round
                            brand.withAlphaComponent(0.68).setStroke()
                            arcIn.stroke()
                        }
                    } else {
                        let pct = item.h5Pct ?? item.d7Pct ?? 0
                        let r = 7.6 * scale
                        let w = 2.2 * scale
                        let base = NSBezierPath()
                        base.appendArc(withCenter: center, radius: r, startAngle: 0, endAngle: 360)
                        base.lineWidth = w
                        ringTrack.setStroke()
                        base.stroke()
                        if pct > 0 {
                            let arc = NSBezierPath()
                            arc.appendArc(withCenter: center, radius: r, startAngle: -90,
                                          endAngle: -90 + 360 * CGFloat(pct / 100.0), clockwise: false)
                            arc.lineWidth = w
                            arc.lineCapStyle = .round
                            brand.setStroke()
                            arc.stroke()
                        }
                    }
                    SvgIcons.draw(item.id, in: CGRect(x: center.x - 4, y: center.y - 4, width: 8, height: 8), color: brand, ctx: ctx)
                    let metaX = left + 21
                    if let rstStr {
                        let totalH: CGFloat = 18.5
                        let topY = (barH - totalH) / 2
                        pctStr.draw(at: NSPoint(x: metaX, y: topY + (9.5 - pctSize.height) / 2))
                        rstStr.draw(at: NSPoint(x: metaX, y: topY + 9.5 + (9.0 - rstSize.height) / 2))
                    } else {
                        pctStr.draw(at: NSPoint(x: metaX, y: (barH - pctSize.height) / 2))
                    }
                }

            case "dual":
                let effectiveRows: [WindowView] = item.rows.isEmpty
                    ? [WindowView(isD7: false, tag: "–", usedPercent: 0, fillPercent: 0,
                                  displayText: item.loading ? "…" : "–", resetText: "", severity: .normal, isDim: true)]
                    : item.rows
                let prepared = effectiveRows.map { r -> (tag: NSAttributedString, tagSize: NSSize, val: NSAttributedString, valSize: NSSize, rst: NSAttributedString?, rstSize: NSSize) in
                    let tStr = attr(r.tag, fontTag, fgDim)
                    let vFont = r.isDim ? fontDualDim : (r.severity != .normal ? fontDualH5 : (r.isD7 ? fontDualD7 : fontDualH5))
                    let vBase = r.isDim ? fgDim : (r.isD7 ? fgMid : fg)
                    let vStr = attr(r.displayText, vFont, sevTextColor(r.severity, defaultColor: vBase))
                    let rStr = model.showReset ? attr(r.resetText, fontRst7, fgMid) : nil
                    return (tStr, tStr.size(), vStr, vStr.size(), rStr, rStr?.size() ?? .zero)
                }
                let tagCol: CGFloat = 11
                let valCol = max(22, ceil(prepared.map(\.valSize.width).max() ?? 0))
                let rstCol = model.showReset ? max(23, ceil(prepared.map(\.rstSize.width).max() ?? 0)) : 0
                let rowW = tagCol + 2 + valCol + (model.showReset ? 2 + rstCol : 0)
                let itemW = 13 + 2 + rowW
                itemWidths.append(itemW)
                drawBlocks.append { left, ctx in
                    SvgIcons.draw(item.id, in: CGRect(x: left, y: (barH - 13) / 2, width: 13, height: 13), color: brand, ctx: ctx)
                    let rx = left + 15
                    let rowH: CGFloat = 9.5
                    let gapY: CGFloat = prepared.count > 1 ? 1.0 : 0
                    let totalH = CGFloat(prepared.count) * rowH + gapY * CGFloat(prepared.count - 1)
                    let startY = (barH - totalH) / 2
                    for (idx, row) in prepared.enumerated() {
                        let ry = startY + CGFloat(idx) * (rowH + gapY)
                        let baseline = ry + rowH - 1.5
                        row.tag.draw(at: NSPoint(x: rx + tagCol - row.tagSize.width, y: baseline - fontTag.ascender))
                        row.val.draw(at: NSPoint(x: rx + tagCol + 2 + valCol - row.valSize.width, y: baseline - fontDualH5.ascender))
                        if let rst = row.rst {
                            rst.draw(at: NSPoint(x: rx + tagCol + 2 + valCol + 2 + rstCol - row.rstSize.width, y: baseline - fontRst7.ascender))
                        }
                    }
                }

            case "mini":
                let pctStr = attr(item.mainText, fontMiniPct, sevTextColor(item.mainSeverity, defaultColor: fg))
                let pctSize = pctStr.size()
                let pctCol = max(24, ceil(pctSize.width))
                let rstStr = model.showReset ? attr(item.mainReset, fontMiniRst, fgMid) : nil
                let rstSize = rstStr?.size() ?? .zero
                let rstCol = model.showReset ? max(22, ceil(rstSize.width)) : 0
                let itemW: CGFloat = 12 + 2 + pctCol + (model.showReset ? 2 + rstCol : 0)
                itemWidths.append(itemW)
                drawBlocks.append { left, ctx in
                    SvgIcons.draw(item.id, in: CGRect(x: left, y: (barH - 12) / 2, width: 12, height: 12), color: brand, ctx: ctx)
                    let px = left + 14
                    let baseline = barH / 2 + fontMiniPct.capHeight / 2
                    pctStr.draw(at: NSPoint(x: px + pctCol - pctSize.width, y: baseline - fontMiniPct.ascender))
                    if let rstStr {
                        rstStr.draw(at: NSPoint(x: px + pctCol + 2 + rstCol - rstSize.width, y: baseline - fontMiniRst.ascender))
                    }
                }

            default:
                let hasWindows = !item.rows.isEmpty
                let single = item.rows.count <= 1
                let pillH: CGFloat = single ? 13.0 : 9.5
                let pillR: CGFloat = single ? 3.0 : 2.5
                let pillW: CGFloat = model.showReset ? 50.0 : 30.0
                let tagW: CGFloat = hasWindows ? 11.0 : 0.0
                let rowW: CGFloat = (hasWindows ? tagW + 2.0 : 0.0) + pillW
                let itemW: CGFloat = 13.0 + 2.0 + rowW
                let pctFont = single ? fontPillSinglePct : fontPillPct

                let prepared: [(row: WindowView?, tag: NSAttributedString?, tagSize: NSSize, pct: NSAttributedString, pctSize: NSSize, rst: NSAttributedString?, rstSize: NSSize)]
                if hasWindows {
                    prepared = item.rows.map { r in
                        let t = attr(r.tag, fontTag, fgMid)
                        let isHot = r.severity == .hot
                        let pColor = isHot ? NSColor.white : fg
                        let pShadow = isHot ? hotPillShadow : pillShadow
                        let p = attr(r.displayText, pctFont, pColor, shadow: pShadow)
                        let rst = model.showReset ? attr(r.resetText, fontRst7, pillRstColor, shadow: pillShadow) : nil
                        return (r, t, t.size(), p, p.size(), rst, rst?.size() ?? .zero)
                    }
                } else {
                    let fallback = attr(item.loading ? "…" : "–", pctFont, fg, shadow: pillShadow)
                    prepared = [(nil, nil, .zero, fallback, fallback.size(), nil, .zero)]
                }

                itemWidths.append(itemW)
                drawBlocks.append { left, ctx in
                    SvgIcons.draw(item.id, in: CGRect(x: left, y: (barH - 13) / 2, width: 13, height: 13), color: brand, ctx: ctx)
                    let rx = left + 15
                    let gapY: CGFloat = prepared.count > 1 ? 1.5 : 0
                    let totalH = CGFloat(prepared.count) * pillH + gapY * CGFloat(prepared.count - 1)
                    let startY = (barH - totalH) / 2

                    for (idx, entry) in prepared.enumerated() {
                        let ry = startY + CGFloat(idx) * (pillH + gapY)
                        if let tag = entry.tag {
                            tag.draw(at: NSPoint(x: rx + tagW - entry.tagSize.width, y: ry + (pillH - entry.tagSize.height) / 2))
                        }
                        let pillX = rx + (hasWindows ? tagW + 2.0 : 0.0)
                        let pillRect = NSRect(x: pillX, y: ry, width: pillW, height: pillH)
                        let sev = entry.row?.severity ?? .normal

                        let pillBg: NSColor
                        if sev == .warm {
                            pillBg = NSColor(srgbRed: 1, green: 210 / 255, blue: 110 / 255, alpha: 0.14)
                        } else if isDark {
                            pillBg = NSColor(white: 0, alpha: sev == .hot ? 0.24 : 0.28)
                        } else {
                            pillBg = NSColor(white: 0, alpha: 0.08)
                        }
                        let pillPath = NSBezierPath(roundedRect: pillRect, xRadius: pillR, yRadius: pillR)
                        pillBg.setFill()
                        pillPath.fill()

                        if let row = entry.row, row.fillPercent > 0 {
                            ctx.saveGState()
                            pillPath.addClip()
                            let fillW = pillW * CGFloat(row.fillPercent / 100.0)
                            let fillRect = NSRect(x: pillX, y: ry, width: fillW, height: pillH)
                            let fillColor: NSColor
                            switch row.severity {
                            case .hot: fillColor = isDark ? darkHotFill : lightHotFill
                            case .warm: fillColor = isDark ? darkWarmFill : lightWarmFill
                            case .normal:
                                let alpha: CGFloat = isDark ? (row.isD7 ? 0.66 : 0.82) : (row.isD7 ? 0.52 : 0.68)
                                fillColor = brand.withAlphaComponent(alpha)
                            }
                            let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: 2.0, yRadius: 2.0)
                            fillColor.setFill()
                            fillPath.fill()
                            ctx.restoreGState()
                        }

                        if !(isDark && sev == .hot) {
                            let strokeRect = pillRect.insetBy(dx: 0.25, dy: 0.25)
                            let strokePath = NSBezierPath(roundedRect: strokeRect, xRadius: max(0, pillR - 0.25), yRadius: max(0, pillR - 0.25))
                            strokePath.lineWidth = 0.5
                            (isDark ? NSColor(white: 1, alpha: 0.14) : NSColor(white: 0, alpha: 0.12)).setStroke()
                            strokePath.stroke()
                        }

                        if model.showReset && entry.row != nil {
                            entry.pct.draw(at: NSPoint(x: pillX + 3.5, y: ry + (pillH - entry.pctSize.height) / 2))
                            if let rst = entry.rst {
                                rst.draw(at: NSPoint(x: pillRect.maxX - 3.5 - entry.rstSize.width, y: ry + (pillH - entry.rstSize.height) / 2))
                            }
                        } else {
                            entry.pct.draw(at: NSPoint(x: pillX + (pillW - entry.pctSize.width) / 2, y: ry + (pillH - entry.pctSize.height) / 2))
                        }
                    }
                }
            }
        }

        let contentW = itemWidths.reduce(0, +) + itemGap * CGFloat(max(0, itemWidths.count - 1))
        let totalW = max(24, ceil(padX * 2 + contentW))
        return NSImage(size: NSSize(width: totalW, height: barH), flipped: true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            var x = padX
            for (idx, block) in drawBlocks.enumerated() {
                block(x, ctx)
                x += itemWidths[idx] + itemGap
            }
            return true
        }
    }
}

final class Controller: NSObject, NSApplicationDelegate, WKNavigationDelegate {
    let options: Options
    let scheme: FileScheme
    let collector = UsageCollector()
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

    var clickPoint: NSPoint?
    var panel: KeyPanel?
    var panelView: WKWebView?
    var pinned = false
    var anchorRight: CGFloat?
    var dragOrigin: NSPoint?
    var outsideClicks: Any?
    var toneWatch: NSKeyValueObservation?
    var panelUnloadTask: DispatchWorkItem?
    var ready: Set<ObjectIdentifier> = []
    var refreshTimer: Timer?
    var minuteTimer: Timer?
    var lastRefreshDate: Date?
    var screensSleeping = false
    var lastBarModel: AiBarRenderer.BarModel?
    var limitsWatch: DispatchSourceFileSystemObject?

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

    func makePanelWebView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(scheme, forURLScheme: FileScheme.name)
        config.userContentController.add(Relay { [weak self] in self?.received($0) }, name: "aibar")
        let web = WKWebView(frame: .zero, configuration: config)
        web.setValue(false, forKey: "drawsBackground")
        web.underPageBackgroundColor = .clear
        web.navigationDelegate = self
        web.load(URLRequest(url: URL(string: "\(FileScheme.name)://app/ai-bar.html?view=panel")!))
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
        button.imagePosition = .imageOnly
        button.target = self
        button.action = #selector(clicked)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        drawBar()
        toneWatch = button.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.drawBar() }
        }

        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(self, selector: #selector(screensDidSleep), name: NSWorkspace.screensDidSleepNotification, object: nil)
        ws.addObserver(self, selector: #selector(screensDidWake), name: NSWorkspace.screensDidWakeNotification, object: nil)

        watchClaudeLimits()
        readClaudeLimits()
        refreshDue()
        startTimers()
    }

    func watchClaudeLimits() {
        let fd = open(collector.cacheURL.deletingLastPathComponent().path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in self?.readClaudeLimits() }
        source.setCancelHandler { close(fd) }
        source.resume()
        limitsWatch = source
    }

    func readClaudeLimits() {
        guard let index = state.providers.firstIndex(where: { $0.id == "claude" }), state.settings.enabled["claude"] ?? true,
              let next = collector.claudeSnapshot(newerThan: state.providers[index]) else { return }
        state.providers[index] = next
        collector.saveCache(providers: state.providers, lastRefreshAt: state.lastRefreshAt)
        drawBar()
        pushPanel()
    }

    func refreshDue() {
        let due = state.providers.filter { (state.settings.enabled[$0.id] ?? ($0.id != "kiro")) && collector.isDue($0) }
        if !due.isEmpty { triggerRefresh(only: Set(due.map(\.id))) }
    }

    func startTimers() {
        guard !screensSleeping else { return }
        if refreshTimer == nil {
            let rt = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
                self?.refreshDue()
            }
            rt.tolerance = 15
            refreshTimer = rt
        }
        updateMinuteTimer()
    }

    func updateMinuteTimer() {
        let needed = !screensSleeping && (state.settings.showReset || panelView != nil)
        if needed {
            if minuteTimer == nil {
                let mt = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
                    guard let self else { return }
                    if self.state.settings.showReset { self.drawBar() }
                    if self.panelView != nil { self.pushPanel() }
                }
                mt.tolerance = 5
                minuteTimer = mt
            }
        } else if let minuteTimer {
            minuteTimer.invalidate()
            self.minuteTimer = nil
        }
    }

    func stopTimers() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        minuteTimer?.invalidate()
        minuteTimer = nil
    }

    @objc func screensDidSleep() {
        screensSleeping = true
        stopTimers()
    }

    @objc func screensDidWake() {
        screensSleeping = false
        startTimers()
        refreshDue()
        if state.settings.showReset { drawBar() }
        if panelView != nil { pushPanel() }
    }

    func drawBar() {
        guard let button = item.button else { return }
        let isDark = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let model = AiBarRenderer.makeModel(state: state, isDark: isDark, collector: collector)
        if model == lastBarModel, button.image != nil { return }
        lastBarModel = model
        let image = AiBarRenderer.render(model)
        item.length = image.size.width
        button.image = image
    }

    func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) {
        pushPanel()
    }

    private func encodeStateJS() -> String? {
        guard let data = try? JSONEncoder().encode(state),
              let json = String(data: data, encoding: .utf8) else { return nil }
        return "window.aiRender?.(\(json))"
    }

    func pushPanel() {
        guard let panelView, let js = encodeStateJS() else { return }
        panelView.evaluateJavaScript(js)
    }

    func triggerRefresh(only: Set<String>? = nil) {
        let enabled = state.settings.enabled
        state.refreshing = true
        pushPanel()
        collector.refreshAll(
            existing: state.providers,
            enabled: enabled,
            only: only,
            onPartial: { [weak self] updated in
                guard let self else { return }
                if let idx = self.state.providers.firstIndex(where: { $0.id == updated.id }) {
                    self.state.providers[idx] = updated
                }
                self.drawBar()
                self.pushPanel()
            },
            onComplete: { [weak self] ts, rerun in
                guard let self else { return }
                self.state.refreshing = false
                self.state.lastRefreshAt = ts
                self.lastRefreshDate = Date()
                self.collector.saveCache(providers: self.state.providers, lastRefreshAt: ts)
                self.drawBar()
                self.pushPanel()
                if rerun {
                    self.triggerRefresh()
                }
            }
        )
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
            let web = makePanelWebView()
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
        pushPanel()
        panel.orderFrontRegardless()
        panel.makeKey()
        updateMinuteTimer()
        watchOutside()
        if lastRefreshDate.map({ Date().timeIntervalSince($0) > 180 }) ?? true {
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
            self.updateMinuteTimer()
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
            pushPanel()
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
            updateMinuteTimer()
            drawBar()
            pushPanel()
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
