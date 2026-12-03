import AppKit
import RedCore

/// Keyboard, hover, window and menu events, and the native request dialogs.
extension AppKitBackend {
    private static let specialKeys: [UInt16: String] = [
        123: "left", 124: "right", 125: "down", 126: "up", 116: "page-up", 121: "page-down", 115: "home", 119: "end",
        117: "delete", 114: "insert", 122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7",
        100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
    ]

    /// The `event/key` value for a key press: a word for special keys, otherwise a char.
    func keyValue(_ event: NSEvent) -> Value {
        if let name = AppKitBackend.specialKeys[event.keyCode] { return .word(name) }
        switch event.keyCode {
        case 36, 76: return .char(13)
        case 48: return .char(9)
        case 51: return .char(8)
        case 53: return .char(27)
        default:
            guard let s = event.characters?.unicodeScalars.first else { return .none }
            return .char(s.value)
        }
    }

    func faceFlags(_ face: Context) -> [String] {
        switch Face.get(face, "flags") {
        case .word(let w): return [w.name.lowercased()]
        case .block(let b): return b.buf.cells.compactMap { $0.anyWord?.name.lowercased() }
        default: return []
        }
    }

    func hasActor(_ face: Context, _ names: [String]) -> Bool {
        guard case .object(let actors) = Face.get(face, "actors") else { return false }
        return names.contains { actors.find(Symbols.intern($0)) >= 0 }
    }

    func wantsKeys(_ face: Context) -> Bool {
        Face.type(face) == "window" || faceFlags(face).contains("focusable")
            || hasActor(face, ["on-key", "on-key-down", "on-key-up"])
    }

    func wantsEveryMove(_ face: Context) -> Bool {
        if faceFlags(face).contains("all-over") { return true }
        if case .block(let opts) = Face.get(face, "options"), option(opts, "drag-on") != nil { return true }
        return false
    }

    // MARK: Window events

    private func windowFace(_ window: NSWindow) -> Context? {
        for (h, obj) in objects where obj === window { return face(forHandle: h) }
        return nil
    }

    private func syncGeometry(_ window: NSWindow, _ face: Context) {
        let screenHeight = NSScreen.screens.first?.frame.height ?? 900
        let content = window.contentRect(forFrameRect: window.frame)
        Face.setQuiet(face, "offset", .pair(Int32(content.minX), Int32(screenHeight - content.maxY)))
        Face.setQuiet(face, "size", .pair(Int32(content.width), Int32(content.height)))
    }

    public func windowDidMove(_ notification: Notification) {
        guard let w = notification.object as? NSWindow, let face = windowFace(w) else { return }
        syncGeometry(w, face)
        send("move", face: face)
    }

    public func windowDidResize(_ notification: Notification) {
        guard let w = notification.object as? NSWindow, let face = windowFace(w) else { return }
        syncGeometry(w, face)
        send(w.inLiveResize ? "resizing" : "resize", face: face)
    }

    public func windowDidEndLiveResize(_ notification: Notification) {
        guard let w = notification.object as? NSWindow, let face = windowFace(w) else { return }
        syncGeometry(w, face)
        send("resize", face: face)
    }

    /// Gives keyboard focus to the face named by `window/selected`.
    func applyFocus(_ window: NSWindow, _ windowFace: Context) {
        guard case .object(let target) = Face.get(windowFace, "selected"), let h = Face.handle(target),
            let view = objects[h] as? NSView
        else { return }
        var responder: NSView = view
        if let area = view as? RedAreaView { responder = area.textView }
        if window.firstResponder !== responder { window.makeFirstResponder(responder) }
    }

    // MARK: Menus

    /// Builds a menu from a Red menu block: ["Label" id "Label" ["Sub" id] --- ...].
    func buildMenu(_ block: Series, title: String, handle: Int) -> NSMenu {
        let menu = NSMenu(title: title)
        let cells = block.buf.cells
        var i = block.head
        while i < cells.count {
            if let w = cells[i].anyWord, w.name.allSatisfy({ $0 == "-" }) {
                menu.addItem(.separator())
                i += 1
                continue
            }
            guard let label = cells[i].anyString?.string else {
                i += 1
                continue
            }
            let item = NSMenuItem(title: label, action: nil, keyEquivalent: "")
            if i + 1 < cells.count, case .block(let sub) = cells[i + 1] {
                item.submenu = buildMenu(sub, title: label, handle: handle)
                i += 2
            } else if i + 1 < cells.count, let id = cells[i + 1].anyWord {
                item.target = self
                item.action = #selector(menuPicked(_:))
                item.tag = handle
                item.representedObject = id.name
                i += 2
            } else {
                i += 1
            }
            menu.addItem(item)
        }
        return menu
    }

    @objc func menuPicked(_ sender: NSMenuItem) {
        guard let face = face(forHandle: sender.tag), let name = sender.representedObject as? String else { return }
        send("menu", face: face, picked: .word(name))
    }

    /// Installs a window's `menu` facet in the menu bar (after the application menu).
    func installWindowMenu(_ face: Context, handle: Int) {
        guard case .block(let block) = Face.get(face, "menu"), let main = NSApp.mainMenu else { return }
        while main.items.count > 1 { main.removeItem(at: main.items.count - 1) }
        let built = buildMenu(block, title: "", handle: handle)
        for item in built.items {
            built.removeItem(item)
            if item.submenu == nil {
                // a top-level entry without a submenu still needs one to show in the bar
                let holder = NSMenuItem(title: item.title, action: nil, keyEquivalent: "")
                let sub = NSMenu(title: item.title)
                sub.addItem(item)
                holder.submenu = sub
                main.addItem(holder)
            } else {
                main.addItem(item)
            }
        }
    }

    /// Chooses a menu-bar item by its Red id, as if the person had picked it (for scripted checks).
    public func pickMenu(_ id: String) -> Bool {
        func find(_ menu: NSMenu) -> NSMenuItem? {
            for item in menu.items {
                if let name = item.representedObject as? String, name.lowercased() == id.lowercased() { return item }
                if let sub = item.submenu, let hit = find(sub) { return hit }
            }
            return nil
        }
        guard let main = NSApp.mainMenu, let item = find(main), let action = item.action else { return false }
        return NSApp.sendAction(action, to: item.target, from: item)
    }

    // MARK: Request dialogs

    func requestFile(title: String?, name: String?, filters: [String], save: Bool, multi: Bool) -> Value {
        EventLoop.ensureApp(regular: true)
        if save {
            let panel = NSSavePanel()
            if let title { panel.title = title }
            if let name {
                let url = URL(fileURLWithPath: name)
                panel.directoryURL = url.deletingLastPathComponent()
                panel.nameFieldStringValue = url.lastPathComponent
            }
            guard panel.runModal() == .OK, let url = panel.url else { return .none }
            return .file(Str(url.path))
        }
        let panel = NSOpenPanel()
        if let title { panel.title = title }
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = multi
        if let name { panel.directoryURL = URL(fileURLWithPath: name).deletingLastPathComponent() }
        let extensions = filters.compactMap { f -> String? in
            guard let dot = f.lastIndex(of: "."), f.hasPrefix("*") else { return nil }
            let ext = String(f[f.index(after: dot)...])
            return ext == "*" ? nil : ext
        }
        if !extensions.isEmpty { panel.allowedFileTypes = extensions }
        guard panel.runModal() == .OK else { return .none }
        if multi { return .block(panel.urls.map { Value.file(Str($0.path)) }) }
        guard let url = panel.url else { return .none }
        return .file(Str(url.path))
    }

    func requestDir(title: String?, dir: String?, multi: Bool) -> Value {
        EventLoop.ensureApp(regular: true)
        let panel = NSOpenPanel()
        if let title { panel.title = title }
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = multi
        if let dir { panel.directoryURL = URL(fileURLWithPath: dir) }
        guard panel.runModal() == .OK else { return .none }
        func dirFile(_ url: URL) -> Value { .file(Str(url.path.hasSuffix("/") ? url.path : url.path + "/")) }
        if multi { return .block(panel.urls.map(dirFile)) }
        guard let url = panel.url else { return .none }
        return dirFile(url)
    }
}
