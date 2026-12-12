import AppKit
import Foundation
import SQLite3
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
        if ext == "json" || ext == "html" {
            headers["Cache-Control"] = "no-store"
        } else if ext == "woff2" || ext == "css" || ext == "js" || ext == "jsx" {
            headers["Cache-Control"] = "max-age=3600"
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

struct MarketTrend: Decodable, Equatable {
    let dev: Double
}

struct MarketIndex: Decodable, Equatable {
    let key: String
    let name: String
    let fear: Double
    let crowd: Double
    let fearHist: [Double]
    let crowdHist: [Double]
    let trend: MarketTrend?
}

struct MarketData: Decodable, Equatable {
    let generated: String?
    let asof: String
    let live: Bool?
    let indices: [MarketIndex]
}

struct QuoteItem: Decodable, Equatable {
    let key: String
    let name: String
    let short: String?
    let digits: Int
    let unit: String
    let price: Double
    let prev: Double
    let chg: Double
    let stale: Bool?
    let m3: [Double]?
    let day: [Double]?
    let full: Int?
}

struct QuoteGroup: Decodable, Equatable {
    let group: String
    let items: [QuoteItem]
}

struct QuotesData: Decodable, Equatable {
    let generated: Double?
    let market: Double?
    let groups: [QuoteGroup]
}

struct MarketBarSettings: Codable, Equatable {
    static let defaultItems = ["fear", "crowd", "orbit:IXIC", "orbit:GSPC", "^IXIC", "^GSPC"]
    static let validGauges: Set<String> = ["rows", "arc", "pill", "trend"]
    static let validValues: Set<String> = ["chg", "price"]

    var items: [String] = defaultItems
    var gauge: String = "rows"
    var value: String = "chg"

    static func normalizeItems(_ raw: [String]) -> [String] {
        raw.flatMap { $0 == "orbit" ? ["orbit:IXIC", "orbit:GSPC"] : [$0] }
    }

    mutating func applyStorage(key: String, rawValue: String) -> Bool {
        let before = self
        switch key {
        case "mac-bar.market.bar-items":
            if let data = rawValue.data(using: .utf8),
               let arr = try? JSONDecoder().decode([String].self, from: data) {
                items = Self.normalizeItems(arr)
            }
        case "mac-bar.market.bar-gauge":
            if Self.validGauges.contains(rawValue) {
                gauge = rawValue
            }
        case "mac-bar.market.bar-value":
            if Self.validValues.contains(rawValue) {
                value = rawValue
            }
        default:
            return false
        }
        return self != before
    }

    static func loadOrMigrate(from settingsURL: URL) -> (settings: MarketBarSettings, migrated: Bool) {
        if let data = try? Data(contentsOf: settingsURL),
           var decoded = try? JSONDecoder().decode(MarketBarSettings.self, from: data) {
            decoded.items = normalizeItems(decoded.items)
            if !validGauges.contains(decoded.gauge) { decoded.gauge = "rows" }
            if !validValues.contains(decoded.value) { decoded.value = "chg" }
            return (decoded, false)
        }

        var seeded = MarketBarSettings()
        var foundAny = false
        let bundleId = Bundle.main.bundleIdentifier ?? "com.dotfiles.market-bar"
        var roots = [
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/WebKit/\(bundleId)/WebsiteData/Default", isDirectory: true)
        ]
        if bundleId != "com.dotfiles.market-bar" {
            roots.append(
                FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Library/WebKit/com.dotfiles.market-bar/WebsiteData/Default", isDirectory: true)
            )
        }

        for root in roots {
            guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { continue }
            for case let fileURL as URL in enumerator where fileURL.lastPathComponent == "localstorage.sqlite3" {
                var db: OpaquePointer?
                guard sqlite3_open_v2(fileURL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
                    if db != nil { sqlite3_close(db) }
                    continue
                }
                defer { sqlite3_close(db) }
                let sql = "SELECT key, value FROM ItemTable WHERE key IN ('mac-bar.market.bar-items', 'mac-bar.market.bar-gauge', 'mac-bar.market.bar-value')"
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { continue }
                defer { sqlite3_finalize(stmt) }
                while sqlite3_step(stmt) == SQLITE_ROW {
                    guard let cKey = sqlite3_column_text(stmt, 0) else { continue }
                    let key = String(cString: cKey)
                    let bytes = sqlite3_column_bytes(stmt, 1)
                    guard bytes >= 0, let rawPtr = sqlite3_column_blob(stmt, 1) else { continue }
                    let blob = Data(bytes: rawPtr, count: Int(bytes))
                    if let str = String(data: blob, encoding: .utf16LittleEndian) {
                        _ = seeded.applyStorage(key: key, rawValue: str)
                        foundAny = true
                    }
                }
                if foundAny { break }
            }
            if foundAny { break }
        }
        return (seeded, true)
    }
}

enum MarketBarRenderer {
    private static let names: [String: String] = [
        "fear": "공포",
        "crowd": "쏠림",
        "orbit": "궤도",
    ]

    private static let fearColor = NSColor(srgbRed: 230 / 255, green: 103 / 255, blue: 103 / 255, alpha: 1)
    private static let crowdColor = NSColor(srgbRed: 144 / 255, green: 133 / 255, blue: 233 / 255, alpha: 1)
    private static let orbitColor = NSColor(srgbRed: 25 / 255, green: 158 / 255, blue: 112 / 255, alpha: 1)
    private static let darkUpColor = NSColor(srgbRed: 1, green: 138 / 255, blue: 128 / 255, alpha: 1)
    private static let darkDownColor = NSColor(srgbRed: 130 / 255, green: 177 / 255, blue: 1, alpha: 1)
    private static let lightUpColor = NSColor(srgbRed: 224 / 255, green: 53 / 255, blue: 43 / 255, alpha: 1)
    private static let lightDownColor = NSColor(srgbRed: 10 / 255, green: 111 / 255, blue: 224 / 255, alpha: 1)

    private static let fontBadgeName = NSFont.systemFont(ofSize: 9.5, weight: .regular)
    private static let fontBadgeVal = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
    private static let fontGaugeVal = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .bold)
    private static let fontTickName = NSFont.systemFont(ofSize: 8.5, weight: .regular)
    private static let fontTickVal = NSFont.monospacedDigitSystemFont(ofSize: 10.0, weight: .semibold)
    private static let fontQuoteName = NSFont.systemFont(ofSize: 8.0, weight: .regular)
    private static let fontQuoteVal = NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .semibold)
    private static let fontEmpty = NSFont.systemFont(ofSize: 10.0, weight: .regular)

    private static let isoFormatter = ISO8601DateFormatter()
    private static let priceFormatterLock = NSLock()
    private static var priceFormatters: [Int: NumberFormatter] = [:]

    private static func formatPrice(_ value: Double, digits: Int) -> String {
        let d = max(0, min(2, digits))
        priceFormatterLock.lock()
        defer { priceFormatterLock.unlock() }
        let nf: NumberFormatter
        if let cached = priceFormatters[d] {
            nf = cached
        } else {
            let created = NumberFormatter()
            created.locale = Locale(identifier: "en_US_POSIX")
            created.numberStyle = .decimal
            created.usesGroupingSeparator = true
            created.minimumFractionDigits = d
            created.maximumFractionDigits = d
            priceFormatters[d] = created
            nf = created
        }
        return nf.string(from: NSNumber(value: value)) ?? String(format: "%.\(d)f", value)
    }

    private static func formatDelta(_ value: Double, unit: String) -> String {
        let digits = unit == "bp" ? 0 : 2
        let prefix = value > 0 ? "+" : ""
        let clean = value == 0 ? 0.0 : value
        return "\(prefix)\(String(format: "%.\(digits)f", clean))\(unit)"
    }

    private static func formatSigned(_ value: Double) -> String {
        let prefix = value > 0 ? "+" : ""
        let clean = value == 0 ? 0.0 : value
        let body = (value < 0 && abs(value) < 0.5) ? "-0" : String(format: "%.0f", clean)
        return "\(prefix)\(body)%"
    }

    private static func dialAt(_ v: Double) -> Double {
        let low = log(0.5)
        let high = log(2.0)
        let clamped = max(-50.0, min(100.0, v))
        return 100.0 * (log(1.0 + clamped / 100.0) - low) / (high - low)
    }

    static func isStale(_ asof: String) -> Bool {
        guard let date = isoFormatter.date(from: "\(asof)T21:00:00Z") else { return false }
        return Date().timeIntervalSince(date) > 5 * 86400
    }

    private static func tone(for axis: String) -> NSColor {
        switch axis {
        case "fear": return fearColor
        case "crowd": return crowdColor
        default: return orbitColor
        }
    }

    static func render(market: MarketData, quotes: QuotesData?, settings: MarketBarSettings, isDark: Bool, stale: Bool) -> NSImage? {
        guard let main = market.indices.first else { return nil }

        let fg = isDark ? NSColor(white: 1, alpha: 0.92) : NSColor(white: 0, alpha: 0.85)
        let fgDim = isDark ? NSColor(white: 1, alpha: 0.60) : NSColor(white: 0, alpha: 0.55)
        let fgFaint = isDark ? NSColor(white: 1, alpha: 0.25) : NSColor(white: 0, alpha: 0.18)
        let upColor = isDark ? darkUpColor : lightUpColor
        let downColor = isDark ? darkDownColor : lightDownColor
        let flatColor = isDark ? NSColor(white: 1, alpha: 0.60) : NSColor(white: 0, alpha: 0.55)

        let pillShadow: NSShadow = {
            let s = NSShadow()
            s.shadowOffset = .zero
            s.shadowBlurRadius = 2.0
            s.shadowColor = NSColor(white: 0, alpha: 0.7)
            return s
        }()

        func attr(_ text: String, _ font: NSFont, _ color: NSColor, kern: CGFloat? = nil, shadow: NSShadow? = nil) -> NSAttributedString {
            var dict: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            if let kern { dict[.kern] = kern }
            if let shadow { dict[.shadow] = shadow }
            return NSAttributedString(string: text, attributes: dict)
        }

        let barH: CGFloat = 22
        let padX: CGFloat = 6
        let gapX: CGFloat = 6

        var blocks: [(width: CGFloat, draw: (CGFloat, CGContext) -> Void)] = []

        func appendBadgeRows(_ rows: [(axis: String, name: String, from: Double, to: Double, text: String, isOrbit: Bool)]) {
            guard !rows.isEmpty else { return }
            let prepared = rows.map { r -> (axis: String, from: Double, to: Double, isOrbit: Bool, name: NSAttributedString, nameSize: NSSize, val: NSAttributedString, valSize: NSSize) in
                let n = attr(r.name, fontBadgeName, fg)
                let v = attr(r.text, fontBadgeVal, fg)
                return (r.axis, r.from, r.to, r.isOrbit, n, n.size(), v, v.size())
            }
            let nameW = ceil(prepared.map(\.nameSize.width).max() ?? 0)
            let minRight: CGFloat = prepared.contains(where: \.isOrbit) ? 29 : 20
            let maxValRight = ceil((prepared.map(\.valSize.width).max() ?? 0) + 4)
            let rightMargin = max(minRight, maxValRight)
            let totalW = nameW + 4 + 26 + rightMargin

            blocks.append((totalW, { left, _ in
                let rowH: CGFloat = 10.5
                let gapY: CGFloat = prepared.count > 1 ? 1.0 : 0.0
                let totalH = CGFloat(prepared.count) * rowH + gapY * CGFloat(prepared.count - 1)
                let startY = (barH - totalH) / 2
                let barX = left + nameW + 4

                for (idx, row) in prepared.enumerated() {
                    let ry = startY + CGFloat(idx) * (rowH + gapY)
                    row.name.draw(at: NSPoint(x: left, y: ry + (rowH - row.nameSize.height) / 2))

                    let barY = ry + (rowH - 3.0) / 2
                    let trackRect = NSRect(x: barX, y: barY, width: 26, height: 3)
                    let trackPath = NSBezierPath(roundedRect: trackRect, xRadius: 1.5, yRadius: 1.5)
                    fgFaint.setFill()
                    trackPath.fill()

                    let span = max(0, min(100, row.to) - max(0, row.from))
                    if span > 0 {
                        let fillX = barX + 26.0 * CGFloat(max(0, min(100, row.from)) / 100.0)
                        let fillW = 26.0 * CGFloat(span / 100.0)
                        let fillRect = NSRect(x: fillX, y: barY, width: fillW, height: 3)
                        let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: 1.5, yRadius: 1.5)
                        tone(for: row.axis).setFill()
                        fillPath.fill()
                    }

                    if row.isOrbit {
                        let tickRect = NSRect(x: barX + 12.5, y: barY - 2.0, width: 1.0, height: 7.0)
                        fgDim.setFill()
                        tickRect.fill()
                    }

                    row.val.draw(at: NSPoint(x: barX + 30.0, y: ry + (rowH - row.valSize.height) / 2))
                }
            }))
        }

        let gaugeAxes: [(axis: String, val: Int, hist: [Double])] = [
            ("fear", Int(main.fear.rounded()), Array(main.fearHist.suffix(63))),
            ("crowd", Int(main.crowd.rounded()), Array(main.crowdHist.suffix(63))),
        ].filter { settings.items.contains($0.axis) }

        if settings.gauge == "rows", !gaugeAxes.isEmpty {
            appendBadgeRows(gaugeAxes.map { g in
                (g.axis, names[g.axis] ?? g.axis, 0, Double(max(0, min(100, g.val))), "\(g.val)", false)
            })
        } else if settings.gauge == "trend" {
            for g in gaugeAxes {
                let tickW: CGFloat = 44
                let tickH: CGFloat = 11
                let nStr = attr(names[g.axis] ?? g.axis, fontTickName, fg)
                let nSize = nStr.size()
                let vStr = attr("\(g.val)", fontTickVal, fg)
                let vSize = vStr.size()
                let axisTone = tone(for: g.axis)
                let hist = g.hist

                blocks.append((tickW, { left, ctx in
                    let topBaseline: CGFloat = 9.5
                    nStr.draw(at: NSPoint(x: left, y: topBaseline - fontTickName.ascender))
                    vStr.draw(at: NSPoint(x: left + tickW - vSize.width, y: topBaseline - fontTickVal.ascender))

                    guard hist.count >= 2, let low = hist.min(), let high = hist.max() else { return }
                    let range = (high - low) == 0 ? 1.0 : (high - low)
                    let chartTop: CGFloat = 10.5
                    let linePath = CGMutablePath()
                    for (idx, val) in hist.enumerated() {
                        let px = left + CGFloat(idx) / CGFloat(hist.count - 1) * tickW
                        let py = chartTop + tickH - 1.0 - CGFloat((val - low) / range) * (tickH - 2.0)
                        if idx == 0 { linePath.move(to: CGPoint(x: px, y: py)) }
                        else { linePath.addLine(to: CGPoint(x: px, y: py)) }
                    }

                    let areaPath = CGMutablePath()
                    areaPath.addPath(linePath)
                    areaPath.addLine(to: CGPoint(x: left + tickW, y: chartTop + tickH))
                    areaPath.addLine(to: CGPoint(x: left, y: chartTop + tickH))
                    areaPath.closeSubpath()

                    ctx.saveGState()
                    ctx.addPath(areaPath)
                    ctx.clip()
                    let cs = CGColorSpaceCreateDeviceRGB()
                    if let grad = CGGradient(
                        colorsSpace: cs,
                        colors: [axisTone.withAlphaComponent(0.5).cgColor, axisTone.withAlphaComponent(0.0).cgColor] as CFArray,
                        locations: [0.0, 1.0]
                    ) {
                        ctx.drawLinearGradient(grad, start: CGPoint(x: left, y: chartTop), end: CGPoint(x: left, y: chartTop + tickH), options: [])
                    }
                    ctx.restoreGState()

                    ctx.saveGState()
                    ctx.addPath(linePath)
                    ctx.setStrokeColor(axisTone.cgColor)
                    ctx.setLineWidth(1.2)
                    ctx.setLineCap(.round)
                    ctx.setLineJoin(.round)
                    ctx.strokePath()
                    ctx.restoreGState()
                    _ = nSize
                }))
            }
        } else {
            for g in gaugeAxes {
                let nStr = attr(names[g.axis] ?? g.axis, fontBadgeName, fg)
                let nSize = nStr.size()
                let axisTone = tone(for: g.axis)
                let clamped = max(0, min(100, g.val))

                if settings.gauge == "pill" {
                    let pillW: CGFloat = 29
                    let pillH: CGFloat = 12
                    let vStr = attr("\(g.val)", fontGaugeVal, .white, shadow: pillShadow)
                    let vSize = vStr.size()
                    let totalW = ceil(nSize.width) + 4 + pillW
                    blocks.append((totalW, { left, ctx in
                        nStr.draw(at: NSPoint(x: left, y: (barH - nSize.height) / 2))
                        let px = left + ceil(nSize.width) + 4
                        let py = (barH - pillH) / 2
                        let pillRect = NSRect(x: px, y: py, width: pillW, height: pillH)
                        let pillPath = NSBezierPath(roundedRect: pillRect, xRadius: 6, yRadius: 6)
                        (isDark ? NSColor(white: 1, alpha: 0.13) : NSColor(white: 0, alpha: 0.12)).setFill()
                        pillPath.fill()
                        if clamped > 0 {
                            ctx.saveGState()
                            pillPath.addClip()
                            axisTone.setFill()
                            NSRect(x: px, y: py, width: pillW * CGFloat(clamped) / 100.0, height: pillH).fill()
                            ctx.restoreGState()
                        }
                        vStr.draw(at: NSPoint(x: px + (pillW - vSize.width) / 2, y: py + (pillH - vSize.height) / 2))
                    }))
                } else {
                    let svgW: CGFloat = 29
                    let vStr = attr("\(g.val)", fontGaugeVal, fg)
                    let vSize = vStr.size()
                    let totalW = ceil(nSize.width) + 4 + svgW
                    blocks.append((totalW, { left, _ in
                        nStr.draw(at: NSPoint(x: left, y: (barH - nSize.height) / 2))
                        let gx = left + ceil(nSize.width) + 4
                        let center = NSPoint(x: gx + 14.5, y: 2.5 + 15.5)
                        let radius: CGFloat = 13.0
                        let base = NSBezierPath()
                        base.appendArc(withCenter: center, radius: radius, startAngle: 180, endAngle: 360, clockwise: false)
                        base.lineWidth = 3.0
                        base.lineCapStyle = .round
                        (isDark ? NSColor(white: 1, alpha: 0.15) : NSColor(white: 0, alpha: 0.15)).setStroke()
                        base.stroke()
                        if clamped > 0 {
                            let on = NSBezierPath()
                            on.appendArc(withCenter: center, radius: radius, startAngle: 180,
                                         endAngle: 180 + 180 * CGFloat(clamped) / 100.0, clockwise: false)
                            on.lineWidth = 3.0
                            on.lineCapStyle = .round
                            axisTone.setStroke()
                            on.stroke()
                        }
                        vStr.draw(at: NSPoint(x: center.x - vSize.width / 2, y: center.y - fontGaugeVal.ascender))
                    }))
                }
            }
        }

        let orbitIndices = market.indices.compactMap { idx -> (key: String, name: String, dev: Double)? in
            guard let trend = idx.trend, settings.items.contains("orbit:\(idx.key)") else { return nil }
            return (idx.key, idx.name, trend.dev)
        }
        if !orbitIndices.isEmpty {
            appendBadgeRows(orbitIndices.map { o in
                let d = dialAt(o.dev)
                return ("orbit", o.name, min(50.0, d), max(50.0, d), formatSigned(o.dev), true)
            })
        }

        let allQuotes = quotes?.groups.flatMap(\.items) ?? []
        let pickedQuotes = allQuotes.filter { settings.items.contains($0.key) }

        for q in pickedQuotes {
            let qTone = q.chg > 0 ? upColor : (q.chg < 0 ? downColor : flatColor)
            let valText = settings.value == "price"
                ? formatPrice(q.price, digits: min(q.digits, 2))
                : formatDelta(q.chg, unit: q.unit)
            let nStr = attr(q.short ?? q.name, fontQuoteName, fg, kern: -0.1)
            let nSize = nStr.size()
            let vStr = attr(valText, fontQuoteVal, qTone)
            let vSize = vStr.size()
            let tickW = max(64, ceil(nSize.width + 3 + vSize.width))
            let qStale = q.stale == true

            blocks.append((tickW, { left, ctx in
                if qStale {
                    ctx.saveGState()
                    ctx.setAlpha(0.45)
                    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
                }
                defer {
                    if qStale {
                        ctx.endTransparencyLayer()
                        ctx.restoreGState()
                    }
                }

                let baseline: CGFloat = 9.5
                nStr.draw(at: NSPoint(x: left, y: baseline - fontQuoteName.ascender))
                vStr.draw(at: NSPoint(x: left + nSize.width + 3, y: baseline - fontQuoteVal.ascender))

                let useDay = (q.day?.count ?? 0) > 1
                let points = useDay ? (q.day ?? []) : (q.m3 ?? [])
                guard points.count > 1 else { return }
                let base = useDay ? q.prev : points[0]
                let slots = max(useDay && (q.full ?? 0) > 0 ? q.full! : points.count, points.count)
                guard slots > 1 else { return }
                let low = min(points.min() ?? base, base)
                let high = max(points.max() ?? base, base)
                let span = (high - low) == 0 ? 1.0 : (high - low)

                func px(_ i: Int) -> CGFloat { left + CGFloat(i) / CGFloat(slots - 1) * tickW }
                func py(_ v: Double) -> CGFloat { 12.75 + CGFloat((high - v) / span) * 7.5 }

                let baseY = py(base)
                ctx.saveGState()
                ctx.setStrokeColor(fgFaint.cgColor)
                ctx.setLineWidth(1.0)
                ctx.move(to: CGPoint(x: left, y: baseY))
                ctx.addLine(to: CGPoint(x: left + tickW, y: baseY))
                ctx.strokePath()
                ctx.restoreGState()

                let linePath = CGMutablePath()
                for (i, v) in points.enumerated() {
                    let pt = CGPoint(x: px(i), y: py(v))
                    if i == 0 { linePath.move(to: pt) }
                    else { linePath.addLine(to: pt) }
                }

                let areaPath = CGMutablePath()
                areaPath.addPath(linePath)
                areaPath.addLine(to: CGPoint(x: px(points.count - 1), y: baseY))
                areaPath.addLine(to: CGPoint(x: left, y: baseY))
                areaPath.closeSubpath()

                ctx.saveGState()
                ctx.addPath(areaPath)
                ctx.setFillColor(qTone.withAlphaComponent(0.30).cgColor)
                ctx.fillPath()
                ctx.restoreGState()

                ctx.saveGState()
                ctx.addPath(linePath)
                ctx.setStrokeColor(qTone.cgColor)
                ctx.setLineWidth(1.2)
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                ctx.strokePath()
                ctx.restoreGState()
            }))
        }

        if blocks.isEmpty {
            let emptyStr = attr("시장", fontEmpty, fg)
            let eSize = emptyStr.size()
            blocks.append((ceil(eSize.width), { left, _ in
                emptyStr.draw(at: NSPoint(x: left, y: (barH - eSize.height) / 2))
            }))
        }

        let contentW = blocks.map(\.width).reduce(0, +) + gapX * CGFloat(max(0, blocks.count - 1))
        let totalW = ceil(padX * 2 + contentW)

        return NSImage(size: NSSize(width: totalW, height: barH), flipped: true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            if stale {
                ctx.saveGState()
                ctx.setAlpha(0.5)
                ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            }
            var x = padX
            for block in blocks {
                block.draw(x, ctx)
                x += block.width + gapX
            }
            if stale {
                ctx.endTransparencyLayer()
                ctx.restoreGState()
            }
            return true
        }
    }
}

final class Controller: NSObject, NSApplicationDelegate, WKNavigationDelegate {
    struct BarSignature: Equatable {
        let market: MarketData
        let quotes: QuotesData?
        let settings: MarketBarSettings
        let isDark: Bool
        let stale: Bool
    }

    let options: Options
    let scheme: FileScheme
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let settingsURL: URL
    let dataQueue = DispatchQueue(label: "com.dotfiles.market-bar.data", qos: .utility)
    let ioQueue = DispatchQueue(label: "com.dotfiles.market-bar.io", qos: .utility)

    var settings: MarketBarSettings
    var marketData: MarketData?
    var quotesData: QuotesData?
    var lastBarSignature: BarSignature?

    private var dirSource: DispatchSourceFileSystemObject?
    private var fileSources: [String: (inode: UInt64, source: DispatchSourceFileSystemObject)] = [:]
    private var fileStamps: [String: (mtime: Date, size: Int)] = [:]
    private var reloadWork: DispatchWorkItem?

    var clickPoint: NSPoint?
    var panel: KeyPanel?
    var panelView: WKWebView?
    var pinned = false
    var anchorRight: CGFloat?
    var dragOrigin: NSPoint?
    var outsideClicks: Any?
    var toneWatch: NSKeyValueObservation?
    var panelUnloadTask: DispatchWorkItem?
    var screensSleeping = false
    var ready: Set<ObjectIdentifier> = []
    var lastPanelWidth: CGFloat = 820

    init(_ options: Options) {
        self.options = options
        self.scheme = FileScheme(options)
        let configDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/market-bar", isDirectory: true)
        try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        self.settingsURL = configDir.appendingPathComponent("settings.json")
        let loaded = MarketBarSettings.loadOrMigrate(from: self.settingsURL)
        self.settings = loaded.settings
        super.init()
        if loaded.migrated {
            saveSettings()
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

    func makePanelWebView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(scheme, forURLScheme: FileScheme.name)
        config.userContentController.add(Relay { [weak self] in self?.received($0) }, name: "market")
        let web = WKWebView(frame: .zero, configuration: config)
        web.setValue(false, forKey: "drawsBackground")
        web.underPageBackgroundColor = .clear
        web.navigationDelegate = self
        web.load(URLRequest(url: URL(string: "\(FileScheme.name)://app/market-bar.html?view=panel")!))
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
        button.imagePosition = .imageOnly
        button.target = self
        button.action = #selector(clicked)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        toneWatch = button.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.drawBar() }
        }
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(self, selector: #selector(screensDidSleep), name: NSWorkspace.screensDidSleepNotification, object: nil)
        ws.addObserver(self, selector: #selector(screensDidWake), name: NSWorkspace.screensDidWakeNotification, object: nil)

        startWatchingData()
    }

    private func startWatchingData() {
        let dirURL = options.data
        dataQueue.async { [weak self] in
            guard let self else { return }
            try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
            self.attachDirectoryWatcher()
            self.loadDataFiles(force: true)
        }
    }

    private func attachDirectoryWatcher() {
        if dirSource != nil { return }
        let fd = open(options.data.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .attrib, .extend],
            queue: dataQueue
        )
        src.setEventHandler { [weak self, weak src] in
            guard let self else { return }
            let flags = src?.data ?? []
            if flags.contains(.delete) || flags.contains(.rename) {
                self.dirSource?.cancel()
                self.dirSource = nil
            }
            self.scheduleDataReload()
        }
        src.setCancelHandler {
            close(fd)
        }
        dirSource = src
        src.resume()
    }

    private func ensureFileWatchers() {
        if dirSource == nil {
            try? FileManager.default.createDirectory(at: options.data, withIntermediateDirectories: true)
            attachDirectoryWatcher()
        }
        for name in ["market.json", "quotes.json"] {
            let url = options.data.appendingPathComponent(name)
            var st = stat()
            if stat(url.path, &st) == 0 {
                let ino = st.st_ino
                if let existing = fileSources[name], existing.inode == ino {
                    continue
                }
                fileSources[name]?.source.cancel()
                fileSources.removeValue(forKey: name)

                let fd = open(url.path, O_EVTONLY)
                guard fd >= 0 else { continue }
                let src = DispatchSource.makeFileSystemObjectSource(
                    fileDescriptor: fd,
                    eventMask: [.write, .rename, .delete, .attrib, .extend],
                    queue: dataQueue
                )
                src.setEventHandler { [weak self, weak src] in
                    guard let self else { return }
                    let flags = src?.data ?? []
                    if flags.contains(.delete) || flags.contains(.rename) {
                        self.fileSources[name]?.source.cancel()
                        self.fileSources.removeValue(forKey: name)
                    }
                    self.scheduleDataReload()
                }
                src.setCancelHandler {
                    close(fd)
                }
                fileSources[name] = (ino, src)
                src.resume()
            } else if let existing = fileSources.removeValue(forKey: name) {
                existing.source.cancel()
            }
        }
    }

    private func scheduleDataReload(force: Bool = false) {
        reloadWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.loadDataFiles(force: force)
        }
        reloadWork = work
        dataQueue.asyncAfter(deadline: .now() + (force ? 0 : 0.12), execute: work)
    }

    private func loadDataFiles(force: Bool) {
        ensureFileWatchers()
        var nextMarket: MarketData?
        var marketChanged = false
        var nextQuotes: QuotesData?
        var quotesChanged = false

        let marketURL = options.data.appendingPathComponent("market.json")
        if let attrs = try? FileManager.default.attributesOfItem(atPath: marketURL.path),
           let mtime = attrs[.modificationDate] as? Date,
           let size = (attrs[.size] as? NSNumber)?.intValue {
            let stamp = (mtime, size)
            if force || fileStamps["market.json"].map({ $0.mtime != stamp.0 || $0.size != stamp.1 }) ?? true {
                if let data = try? Data(contentsOf: marketURL),
                   let decoded = try? JSONDecoder().decode(MarketData.self, from: data) {
                    fileStamps["market.json"] = stamp
                    nextMarket = decoded
                    marketChanged = true
                }
            }
        } else if fileStamps["market.json"] != nil {
            fileStamps.removeValue(forKey: "market.json")
            marketChanged = true
        }

        let quotesURL = options.data.appendingPathComponent("quotes.json")
        if let attrs = try? FileManager.default.attributesOfItem(atPath: quotesURL.path),
           let mtime = attrs[.modificationDate] as? Date,
           let size = (attrs[.size] as? NSNumber)?.intValue {
            let stamp = (mtime, size)
            if force || fileStamps["quotes.json"].map({ $0.mtime != stamp.0 || $0.size != stamp.1 }) ?? true {
                if let data = try? Data(contentsOf: quotesURL),
                   let decoded = try? JSONDecoder().decode(QuotesData.self, from: data) {
                    fileStamps["quotes.json"] = stamp
                    nextQuotes = decoded
                    quotesChanged = true
                }
            }
        } else if fileStamps["quotes.json"] != nil {
            fileStamps.removeValue(forKey: "quotes.json")
            quotesChanged = true
        }

        guard marketChanged || quotesChanged || force else { return }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if marketChanged { self.marketData = nextMarket }
            if quotesChanged { self.quotesData = nextQuotes }
            self.drawBar()
            if !self.screensSleeping, let panelView = self.panelView {
                var topics: [String] = []
                if quotesChanged { topics.append("./quotes.json") }
                if marketChanged { topics.append("./market.json") }
                for topic in topics {
                    panelView.evaluateJavaScript(
                        "try{const c=new BroadcastChannel('dotfiles.mac-bar.json:\(topic)');c.postMessage({kind:'poke'});c.close();}catch{}"
                    )
                }
            }
        }
    }

    func drawBar() {
        guard let market = marketData, !market.indices.isEmpty else {
            lastBarSignature = nil
            item.isVisible = false
            return
        }
        guard let button = item.button else { return }
        let isDark = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let stale = MarketBarRenderer.isStale(market.asof)
        let sig = BarSignature(market: market, quotes: quotesData, settings: settings, isDark: isDark, stale: stale)
        if sig == lastBarSignature, button.image != nil, item.isVisible { return }
        lastBarSignature = sig

        guard let image = MarketBarRenderer.render(market: market, quotes: quotesData, settings: settings, isDark: isDark, stale: stale) else {
            item.isVisible = false
            return
        }
        item.isVisible = true
        item.length = image.size.width
        button.image = image
    }

    @objc func screensDidSleep() {
        screensSleeping = true
        panelView?.evaluateJavaScript("window.marketSleep?.(true)")
    }

    @objc func screensDidWake() {
        screensSleeping = false
        dataQueue.async { [weak self] in
            self?.scheduleDataReload(force: true)
        }
        drawBar()
        panelView?.evaluateJavaScript("window.marketSleep?.(false)")
    }

    func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) {
        if screensSleeping { web.evaluateJavaScript("window.marketSleep?.(true)") }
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
        dataQueue.async { [weak self] in
            self?.scheduleDataReload(force: true)
        }
        if let panelView {
            panelView.reload()
            watchReady(panelView)
        }
    }

    func showPanel() {
        panelUnloadTask?.cancel()
        panelUnloadTask = nil
        if panel == nil {
            let web = makePanelWebView()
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

    private func syncPanelStorage(_ web: WKWebView) {
        let js = """
        [localStorage.getItem('mac-bar.market.bar-items'),
         localStorage.getItem('mac-bar.market.bar-gauge'),
         localStorage.getItem('mac-bar.market.bar-value')]
        """
        web.evaluateJavaScript(js) { [weak self, weak web] result, _ in
            guard let self, let arr = result as? [Any], arr.count == 3 else { return }
            let keys = ["mac-bar.market.bar-items", "mac-bar.market.bar-gauge", "mac-bar.market.bar-value"]
            var changed = false
            var missingKeys: [String] = []
            for (idx, key) in keys.enumerated() {
                if let str = arr[idx] as? String {
                    if self.settings.applyStorage(key: key, rawValue: str) {
                        changed = true
                    }
                } else {
                    missingKeys.append(key)
                }
            }
            if changed {
                self.saveSettings()
                self.drawBar()
            }
            if !missingKeys.isEmpty, let web {
                let encodedItems = (try? JSONSerialization.data(withJSONObject: self.settings.items))
                    .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
                let pairs: [String: String] = [
                    "mac-bar.market.bar-items": encodedItems,
                    "mac-bar.market.bar-gauge": self.settings.gauge,
                    "mac-bar.market.bar-value": self.settings.value,
                ]
                for key in missingKeys {
                    guard let val = pairs[key],
                          let data = try? JSONSerialization.data(withJSONObject: [key, val]),
                          let args = String(data: data, encoding: .utf8) else { continue }
                    web.evaluateJavaScript("try{const [k,v]=\(args);localStorage.setItem(k,v);window.marketStorage?.(k,v);}catch{}")
                }
            }
        }
    }

    func received(_ message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String,
              let web = message.webView else { return }
        let number = { (key: String) in CGFloat((body[key] as? NSNumber)?.doubleValue ?? 0) }
        switch type {
        case "ready":
            ready.insert(ObjectIdentifier(web))
            syncPanelStorage(web)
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
            let key = (body["key"] as? String) ?? ""
            let value = (body["value"] as? String) ?? ""
            if settings.applyStorage(key: key, rawValue: value) {
                saveSettings()
                drawBar()
            }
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
