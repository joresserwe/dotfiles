import AppKit
import SwiftUI

struct TerminalTab: Decodable {
    let id: Int
    let workspace, title, program, directory, claude: String
    let preview: [String]

    var appName: String {
        let executable = program.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return ["codex": "Codex", "claude": "Claude", "nvim": "Neovim"][executable] ?? executable
    }
}

struct Folder: Decodable {
    let path, display: String
}

struct Snapshot: Decodable {
    let current: String
    let names, saved: [String]
    let tabs: [TerminalTab]
    let folders: [Folder]?
    let windowID: CGWindowID
    let page: String?
    let index: Int?
}

struct Item: Identifiable {
    let id, title, subtitle, badge, symbol, workspace: String
    let tab: TerminalTab?
    var saved = false
    var path = ""
    var create = false

    var isSession: Bool { path.isEmpty && !create }
}

func folded(_ text: String) -> String {
    text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
}

func fuzzyMatch(_ foldedNeedle: String, _ foldedHaystack: String) -> Bool {
    guard !foldedNeedle.isEmpty else { return true }
    var chars = foldedHaystack.makeIterator()
    return foldedNeedle.allSatisfy { wanted in
        while let next = chars.next() { if next == wanted { return true } }
        return false
    }
}

let claudeStates: [String: (label: String, color: Color)] = [
    "attention": ("Needs input", .red), "working": ("Working", .blue), "done": ("Done", .green),
]

enum Page: String, CaseIterable {
    case workspaces = "Sessions"
    case tabs = "Tabs"
}

enum EditMode { case new, rename }

struct KeyCap: View {
    let shortcut: String

    var body: some View {
        Text(shortcut)
            .font(.system(size: 10, weight: .medium, design: .monospaced))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4).frame(minWidth: 16, minHeight: 16)
            .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 4))
            .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.primary.opacity(0.17), lineWidth: 0.7) }
            .fixedSize().accessibilityHidden(true)
    }
}

private struct SearchItem {
    let item: Item
    let search: String
}

private struct FolderCandidate {
    let item: Item
    let name: String
    let display: String
}

final class Picker: ObservableObject {
    let snapshot: Snapshot
    private let workspaceBaseItems: [SearchItem]
    private let tabBaseItems: [SearchItem]
    private let folderCandidates: [FolderCandidate]
    private var itemsCache: (page: Page, query: String, items: [Item])?
    private var previewCache: (page: Page, id: String, create: Bool, lines: [String])?
    @Published var page = Page.workspaces
    @Published var searching = false
    @Published var query = "" { didSet { index = 0 } }
    @Published var index = 0 {
        didSet {
            pendingClose = nil
            previewTop = selected?.tab != nil ? lastPreviewTop : 0
        }
    }
    @Published var pendingClose: String?
    @Published var previewTop = 0
    @Published var editing: EditMode?
    @Published var name = ""
    @Published var source = ""
    @Published var preview = UserDefaults.standard.bool(forKey: "preview") {
        didSet { UserDefaults.standard.set(preview, forKey: "preview") }
    }
    @Published var error = ""

    init(_ snapshot: Snapshot) {
        self.snapshot = snapshot
        let openWorkspaces = snapshot.names.filter { $0 != snapshot.current }.map { ws in
            let tabs = snapshot.tabs.filter { $0.workspace == ws }
            let programs = tabs.map(\.appName).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            return Item(id: ws, title: ws, subtitle: programs.joined(separator: "  ·  "),
                        badge: "\(tabs.count) \(tabs.count == 1 ? "tab" : "tabs")", symbol: "square.stack.3d.up", workspace: ws, tab: nil)
        }
        let savedWorkspaces = snapshot.saved.map { ws in
            Item(id: "saved:" + ws, title: ws, subtitle: "Saved, not open", badge: "saved",
                 symbol: "clock.arrow.circlepath", workspace: ws, tab: nil, saved: true)
        }
        workspaceBaseItems = (openWorkspaces + savedWorkspaces).map {
            SearchItem(item: $0, search: folded([$0.title, $0.subtitle, $0.badge].joined(separator: " ")))
        }
        tabBaseItems = snapshot.tabs.map { tab in
            let folder = (tab.directory as NSString).lastPathComponent
            let title = tab.title.isEmpty ? [tab.appName, folder].filter { !$0.isEmpty }.joined(separator: " · ") : tab.title
            let item = Item(id: String(tab.id), title: title, subtitle: tab.directory, badge: tab.workspace,
                            symbol: tab.program.contains("codex") || tab.program.contains("claude") ? "sparkle" : "terminal",
                            workspace: tab.workspace, tab: tab)
            return SearchItem(item: item, search: folded([item.title, item.subtitle, item.badge].joined(separator: " ")))
        }
        folderCandidates = (snapshot.folders ?? []).map { folder in
            let name = (folder.path as NSString).lastPathComponent
            let item = Item(id: "folder:" + folder.path, title: name, subtitle: folder.display, badge: "folder",
                            symbol: "folder", workspace: name, tab: nil, path: folder.path)
            return FolderCandidate(item: item, name: folded(name), display: folded(folder.display))
        }
        page = Page(rawValue: snapshot.page ?? "") ?? .workspaces
        index = max(0, min(snapshot.index ?? 0, items.count - 1))
    }

    var validNewName: String? {
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, ![".", ".."].contains(value), !value.contains("/"),
              value.rangeOfCharacter(from: .controlCharacters) == nil,
              !(snapshot.names + snapshot.saved).contains(value) else { return nil }
        return value
    }

    func folderItems(_ foldedQuery: String) -> [Item] {
        guard !foldedQuery.isEmpty else { return [] }
        var byName: [Item] = []
        var byPath: [Item] = []
        for candidate in folderCandidates {
            if fuzzyMatch(foldedQuery, candidate.name) {
                byName.append(candidate.item)
            } else if fuzzyMatch(foldedQuery, candidate.display) {
                byPath.append(candidate.item)
            }
        }
        return Array((byName + byPath).prefix(20))
    }

    var items: [Item] {
        if let cached = itemsCache, cached.page == page, cached.query == query {
            return cached.items
        }
        let base = page == .workspaces ? workspaceBaseItems : tabBaseItems
        let foldedQuery = folded(query)
        let matches = foldedQuery.isEmpty
            ? base.map(\.item)
            : base.compactMap { fuzzyMatch(foldedQuery, $0.search) ? $0.item : nil }
        let result: [Item]
        if page == .workspaces {
            var create: [Item] = []
            if let name = validNewName {
                create = [Item(id: "create", title: "New session “\(name)”", subtitle: "Start in the current folder",
                               badge: "new", symbol: "plus", workspace: name, tab: nil, create: true)]
            }
            result = matches + folderItems(foldedQuery) + create
        } else {
            result = matches
        }
        itemsCache = (page, query, result)
        return result
    }

    var previewLines: [String] {
        guard let row = selected else { return [] }
        if let cached = previewCache, cached.page == page, cached.id == row.id, cached.create == row.create {
            return cached.lines
        }
        let lines: [String]
        if let tab = row.tab {
            lines = tab.preview
        } else if row.create {
            lines = []
        } else if !row.path.isEmpty {
            let entries = (try? FileManager.default.contentsOfDirectory(atPath: row.path)) ?? []
            lines = entries.filter { !$0.hasPrefix(".") }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                .prefix(80).map { entry in
                    var isDirectory: ObjCBool = false
                    FileManager.default.fileExists(atPath: (row.path as NSString).appendingPathComponent(entry), isDirectory: &isDirectory)
                    return isDirectory.boolValue ? entry + "/" : entry
                }
        } else if row.saved {
            lines = ["Saved session, not open.", "↩ restores it."]
        } else {
            lines = snapshot.tabs.filter { $0.workspace == row.workspace }.flatMap { tab in
                let title = tab.title.isEmpty ? tab.appName : tab.title
                return ["▸ \(title)  ·  \(tab.directory)"] + tab.preview.suffix(4).map { "    " + $0 } + [""]
            }
        }
        previewCache = (page, row.id, row.create, lines)
        return lines
    }

    var lastPreviewTop: Int { max(0, previewLines.count - 12) }

    func scrollPreview(_ lines: Int) {
        previewTop = max(0, min(lastPreviewTop, previewTop + lines))
    }

    var selected: Item? { items.indices.contains(index) ? items[index] : nil }
    var height: CGFloat {
        if editing != nil { return error.isEmpty ? 174 : 198 }
        return 125 + CGFloat(max(1, min(items.count, 5))) * 58 + (showPreview ? 181 : 0)
    }
    var showPreview: Bool { preview && !previewLines.isEmpty }

    func setPage(_ value: Page) {
        pendingClose = nil
        editing = nil
        searching = false
        page = value
        query = ""
        error = ""
    }

    func escape() {
        if editing != nil { editing = nil }
        else if searching { searching = false }
        else { finish() }
    }

    func edit(_ mode: EditMode) {
        source = selected.flatMap { $0.isSession ? $0.workspace : nil } ?? snapshot.current
        name = mode == .rename ? source : query
        error = ""
        searching = false
        editing = mode
    }

    func finish(_ result: [String: Any]? = nil) {
        if let result, let data = try? JSONSerialization.data(withJSONObject: result) {
            FileHandle.standardOutput.write(data)
        }
        NSApp.terminate(nil)
    }

    func accept() {
        if let editing {
            let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, ![".", ".."].contains(value), !value.contains("/"),
                  value.rangeOfCharacter(from: .controlCharacters) == nil else {
                error = "Enter a name without slashes or control characters."
                return
            }
            if editing == .rename && value != source && (snapshot.names + snapshot.saved).contains(value) {
                error = "That name is already in use."
                return
            }
            finish(["action": editing == .new ? "new" : "rename", "name": value, "source": source])
        } else if let row = selected {
            if row.create {
                edit(.new)
                accept()
            } else if !row.path.isEmpty { finish(["action": "new", "name": row.workspace, "path": row.path]) }
            else if let tab = row.tab { finish(["action": "tab", "name": tab.id]) }
            else { finish(["action": row.saved ? "restore" : "switch", "name": row.workspace]) }
        } else if page == .workspaces && !query.isEmpty {
            edit(.new)
            accept()
        }
    }

    func jump(_ position: Int) {
        guard items.indices.contains(position) else { return }
        index = position
        accept()
    }

    func close() {
        guard let row = selected, row.isSession else { return }
        guard pendingClose == row.id else {
            pendingClose = row.id
            return
        }
        let position: [String: Any] = ["page": page.rawValue, "index": index]
        if let tab = row.tab { finish(position.merging(["action": "close-tab", "name": tab.id]) { $1 }) }
        else { finish(position.merging(["action": row.saved ? "delete" : "close-workspace", "name": row.workspace]) { $1 }) }
    }
}

struct PanelContent: View {
    @ObservedObject var picker: Picker
    @FocusState private var inputFocused: Bool
    private let accent = Color(red: 0.37, green: 0.39, blue: 0.85)

    private func button(_ label: String, _ shortcut: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) { Text(label); KeyCap(shortcut: shortcut) }
        }
            .buttonStyle(.borderless).foregroundStyle(.primary).fixedSize()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let mode = picker.editing {
                HStack(spacing: 10) {
                    Image(systemName: mode == .new ? "plus.square.on.square" : "pencil").foregroundStyle(accent)
                    Text(mode == .new ? "New session" : "Rename").font(.headline)
                    if mode == .rename { Text(picker.source).foregroundStyle(.secondary).lineLimit(1) }
                    Spacer()
                }.padding(.horizontal, 22).padding(.top, 20)
                TextField("Session name", text: $picker.name)
                    .accessibilityLabel("Session name").textFieldStyle(.roundedBorder).controlSize(.large)
                    .focused($inputFocused).padding(.horizontal, 20).padding(.vertical, 12)
                if !picker.error.isEmpty {
                    Text(picker.error).font(.caption).foregroundStyle(.red).padding(.horizontal, 22)
                }
            } else {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").font(.system(size: 19, weight: .medium)).foregroundStyle(.secondary)
                    TextField(picker.page == .tabs ? "Search apps, folders or tabs" : "Search sessions or folders",
                              text: Binding(get: { picker.query }, set: { value in
                                  if value != picker.query {
                                      picker.searching = true
                                      picker.query = value
                                  }
                              }))
                        .textFieldStyle(.plain).font(.system(size: 19)).focused($inputFocused)
                        .simultaneousGesture(TapGesture().onEnded { picker.searching = true })
                    if !picker.searching { KeyCap(shortcut: "/") }
                    PickerView(page: picker.page, change: picker.setPage)
                }.padding(.horizontal, 19).frame(height: 63)
                Divider()
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            if picker.items.isEmpty {
                                Text(picker.query.isEmpty ? "No other sessions are open" : "No results")
                                    .foregroundStyle(.secondary).frame(maxWidth: .infinity).frame(height: 58)
                            }
                            ForEach(Array(picker.items.enumerated()), id: \.element.id) { index, row in
                                Button {
                                    picker.index = index
                                    picker.accept()
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: row.symbol).font(.system(size: 17, weight: .medium))
                                            .frame(width: 35, height: 35).foregroundStyle(accent)
                                            .background(accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(row.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                                            if !row.subtitle.isEmpty {
                                                Text(row.subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
                                                    .lineLimit(1).truncationMode(.middle)
                                            }
                                        }
                                        Spacer(minLength: 8)
                                        if let state = claudeStates[row.tab?.claude ?? ""] {
                                            HStack(spacing: 4) {
                                                Circle().fill(state.color).frame(width: 7, height: 7)
                                                Text(state.label)
                                            }.font(.caption).foregroundStyle(state.color).fixedSize()
                                        }
                                        Text(row.badge).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                        if index == picker.index { KeyCap(shortcut: "↩") }
                                        else if index < 9 && !picker.searching { KeyCap(shortcut: String(index + 1)) }
                                    }.padding(.horizontal, 10).frame(height: 52)
                                    .background(index == picker.index ? accent.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 10))
                                    .contentShape(Rectangle())
                                }.buttonStyle(.plain).padding(.vertical, 3).id(row.id)
                                .contextMenu {
                                    if row.isSession { Button("Rename") { picker.index = index; picker.edit(.rename) } }
                                }
                            }
                        }.padding(.horizontal, 8)
                    }.onChange(of: picker.selected?.id) { _, id in if let id { scroll.scrollTo(id) } }
                }.padding(.vertical, 6)
                if picker.showPreview {
                    Divider()
                    ScrollViewReader { scroll in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 1) {
                                ForEach(Array(picker.previewLines.enumerated()), id: \.offset) { index, line in
                                    Text(line.isEmpty ? " " : line).lineLimit(1).id(index)
                                }
                            }.font(.system(size: 11, design: .monospaced)).frame(maxWidth: .infinity, alignment: .leading)
                        }.padding(10).frame(height: 180)
                        .onAppear { scroll.scrollTo(picker.previewTop, anchor: .top) }
                        .onChange(of: picker.previewTop) { _, top in scroll.scrollTo(top, anchor: .top) }
                        .onChange(of: picker.selected?.id) { scroll.scrollTo(picker.previewTop, anchor: .top) }
                    }
                }
            }
            Spacer(minLength: 0)
            Divider()
            HStack(spacing: 14) {
                if picker.editing != nil {
                    button("Back", "esc") { picker.editing = nil }
                    Spacer()
                    button("Save", "↩", picker.accept)
                } else {
                    if picker.pendingClose != nil, let row = picker.selected {
                        Text("Press ⌃X again to \(row.saved ? "delete" : "close") \(row.title)")
                            .foregroundStyle(.red).lineLimit(1).truncationMode(.middle)
                    } else {
                        Text(picker.snapshot.current).foregroundStyle(.secondary).lineLimit(1)
                            .truncationMode(.middle).help("Current session")
                    }
                    Spacer()
                    if !picker.searching {
                        HStack(spacing: 4) { Text("Move"); KeyCap(shortcut: "j"); KeyCap(shortcut: "k") }
                            .foregroundStyle(.secondary).help("j or ⌃J moves down, k or ⌃K moves up. Use h and l to switch lists.")
                    }
                    button("Preview", "⌘Y") { picker.preview.toggle() }
                    button("New", "⌃O") { picker.edit(.new) }
                    button("Rename", "⌃R") { picker.edit(.rename) }
                    if let row = picker.selected, row.isSession { button(row.saved ? "Delete" : "Close", "⌃X", picker.close) }
                    button(picker.searching ? "Done" : "Exit", "esc") { picker.escape() }
                }
            }.font(.system(size: 12)).padding(.horizontal, 18).frame(height: 47)
        }
        .frame(maxWidth: .infinity)
        .frame(height: picker.height)
        .background(.regularMaterial)
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(.primary.opacity(0.12)).allowsHitTesting(false) }
        .onAppear { inputFocused = true }
        .onChange(of: picker.searching) { _, active in if active { inputFocused = true } }
        .onChange(of: picker.editing != nil) {
            DispatchQueue.main.async {
                inputFocused = true
                if picker.editing != nil {
                    (NSApp.keyWindow?.firstResponder as? NSTextView)?.selectAll(nil)
                }
            }
        }
    }
}

struct PickerView: View {
    let page: Page
    let change: (Page) -> Void
    var body: some View {
        HStack(spacing: 2) {
            ForEach(Page.allCases, id: \.self) { item in
                Button { change(item) } label: {
                    HStack(spacing: 5) {
                        Text(item.rawValue).font(.system(size: 12, weight: page == item ? .semibold : .regular))
                        KeyCap(shortcut: item == .tabs ? "⌃W" : "⌃B")
                    }.padding(.horizontal, 7).frame(height: 26)
                        .background(.primary.opacity(page == item ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 6))
                }.buttonStyle(.plain).accessibilityAddTraits(page == item ? .isSelected : [])
            }
        }.padding(2).background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8)).fixedSize()
    }
}

final class WorkspacePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

let snapshot = try JSONDecoder().decode(Snapshot.self, from: FileHandle.standardInput.readDataToEndOfFile())
let picker = Picker(snapshot)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let menu = NSMenu()
let editMenu = NSMenu(title: "Edit")
for (title, action, key) in [("Cut", #selector(NSText.cut(_:)), "x"), ("Copy", #selector(NSText.copy(_:)), "c"),
                             ("Paste", #selector(NSText.paste(_:)), "v"), ("Select All", #selector(NSText.selectAll(_:)), "a")] {
    editMenu.addItem(withTitle: title, action: action, keyEquivalent: key)
}
let editItem = NSMenuItem()
editItem.submenu = editMenu
menu.addItem(editItem)
app.mainMenu = menu
let preferredPanelWidth: CGFloat = 760
let panel = WorkspacePanel(contentRect: NSRect(x: 0, y: 0, width: min(preferredPanelWidth, NSScreen.main?.visibleFrame.width ?? preferredPanelWidth), height: picker.height),
                           styleMask: [.borderless], backing: .buffered, defer: false)
panel.title = "kitty Sessions"
panel.isMovableByWindowBackground = true
panel.isOpaque = false
panel.backgroundColor = .clear
panel.hasShadow = true
panel.level = .floating
panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
let host = NSHostingView(rootView: PanelContent(picker: picker))
host.sizingOptions = []
host.wantsLayer = true
host.layer?.cornerRadius = 16
host.layer?.masksToBounds = true
panel.contentView = host
panel.center()
if let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, snapshot.windowID) as? [[String: Any]],
   let bounds = info.first?[kCGWindowBounds as String] as? NSDictionary,
   let rect = CGRect(dictionaryRepresentation: bounds), let primary = NSScreen.screens.first {
    let point = NSPoint(x: rect.midX, y: primary.frame.maxY - rect.midY)
    if let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) {
        let safe = screen.visibleFrame
        var frame = panel.frame
        frame.size.width = min(preferredPanelWidth, safe.width)
        frame.origin.x = max(safe.minX, min(safe.maxX - frame.width, point.x - frame.width / 2))
        let top = primary.frame.maxY - rect.minY - rect.height * 0.18
        frame.origin.y = max(safe.minY, min(safe.maxY - frame.height, top - frame.height))
        panel.setFrame(frame, display: false)
    }
}
let resize = picker.objectWillChange.sink {
    DispatchQueue.main.async {
        var frame = panel.frame
        let delta = picker.height - frame.height
        if delta != 0 {
            frame.origin.y -= delta
            frame.size.height += delta
            panel.setFrame(panel.constrainFrameRect(frame, to: panel.screen), display: true)
        }
    }
}
let keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
    if (panel.firstResponder as? NSTextView)?.hasMarkedText() == true { return event }
    let control = event.modifierFlags.contains(.control)
    switch event.keyCode {
    case 53:
        picker.escape()
    case 36, 76: picker.accept()
    default:
        guard picker.editing == nil else { return event }
        let plain = event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
        let normal = !picker.searching && plain
        if event.keyCode == 125 || (normal && event.keyCode == 38) || (control && [38, 45].contains(event.keyCode)) { picker.index = min(max(0, picker.items.count - 1), picker.index + 1) }
        else if event.keyCode == 126 || (normal && event.keyCode == 40) || (control && [40, 35].contains(event.keyCode)) { picker.index = max(0, picker.index - 1) }
        else if normal && event.keyCode == 4 { if picker.page != .workspaces { picker.setPage(.workspaces) } }
        else if normal && event.keyCode == 37 { if picker.page != .tabs { picker.setPage(.tabs) } }
        else if normal && (event.keyCode == 44 || event.keyCode == 34) { picker.searching = true }
        else if event.keyCode == 48 { picker.setPage(picker.page == .tabs ? .workspaces : .tabs) }
        else if normal, let position = [18, 19, 20, 21, 23, 22, 26, 28, 25].firstIndex(of: event.keyCode) { picker.jump(position) }
        else if control && event.keyCode == 7 { picker.close() }
        else if control && event.keyCode == 31 { picker.edit(.new) }
        else if control && event.keyCode == 15 { picker.edit(.rename) }
        else if control && event.keyCode == 13 { picker.setPage(.tabs) }
        else if control && event.keyCode == 11 { picker.setPage(.workspaces) }
        else if event.modifierFlags.contains(.command) && event.keyCode == 16 { picker.preview.toggle() }
        else if control && picker.showPreview && event.keyCode == 2 { picker.scrollPreview(8) }
        else if control && picker.showPreview && event.keyCode == 32 { picker.scrollPreview(-8) }
        else { return event }
    }
    return nil
}
let deactivate = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification,
                                                       object: app, queue: .main) { _ in picker.finish() }
let parent = getppid()
let parentWatch = DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: .main)
parentWatch.setEventHandler { picker.finish() }
parentWatch.resume()
if parent <= 1 || getppid() != parent {
    DispatchQueue.main.async { picker.finish() }
}
app.activate(ignoringOtherApps: true)
panel.makeKeyAndOrderFront(nil)
app.run()
