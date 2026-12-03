import AppKit
import RedCore

/// `text-list`: a one-column table of the strings in `face/data`.
final class RedListView: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    weak var backend: AppKitBackend?
    var face: Context?
    var items: [String] = []
    let table = NSTableView()
    /// True while Red is pushing a selection, so it is not echoed back as an event.
    var updating = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("c"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.dataSource = self
        table.delegate = self
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        documentView = table
        hasVerticalScroller = true
        borderType = .bezelBorder
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = NSTextField(labelWithString: row < items.count ? items[row] : "")
        cell.lineBreakMode = .byTruncatingTail
        if let backend, let face {
            let a = backend.textAttributes(face)
            cell.font = a.font
            if let c = a.color { cell.textColor = c }
        }
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !updating, let backend, let face else { return }
        let row = table.selectedRow
        Face.setQuiet(face, "selected", row >= 0 ? .int(row + 1) : .none)
        backend.send("select", face: face, picked: .int(row + 1))
        backend.send("change", face: face, picked: .int(row + 1))
    }
}

/// `area`: a multi-line editor.
final class RedAreaView: NSScrollView, NSTextViewDelegate {
    weak var backend: AppKitBackend?
    var face: Context?
    let textView = NSTextView()
    var updating = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        textView.isRichText = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.frame = NSRect(origin: .zero, size: frame.size)
        textView.delegate = self
        textView.allowsUndo = true
        documentView = textView
        hasVerticalScroller = true
        borderType = .bezelBorder
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func textDidChange(_ notification: Notification) {
        guard !updating, let backend, let face else { return }
        backend.storeText(face, textView.string)
        backend.send("change", face: face)
    }

    func textDidBeginEditing(_ notification: Notification) {
        guard let backend, let face else { return }
        backend.send("focus", face: face)
    }

    func textDidEndEditing(_ notification: Notification) {
        guard let backend, let face else { return }
        backend.send("unfocus", face: face)
    }
}

/// `tab-panel`: a row of tabs above the pane; each pane child is one tab's content.
final class RedTabView: RedBaseView {
    let tabs = NSSegmentedControl()
    var titles: [String] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        tabs.segmentStyle = .automatic
        tabs.trackingMode = .selectOne
        tabs.target = self
        tabs.action = #selector(picked(_:))
        addSubview(tabs)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func setTitles(_ new: [String], selected: Int) {
        if new != titles {
            titles = new
            tabs.segmentCount = new.count
            for (i, t) in new.enumerated() { tabs.setLabel(t, forSegment: i) }
            tabs.sizeToFit()
        }
        if selected >= 0 && selected < new.count { tabs.selectedSegment = selected }
        tabs.frame.origin = NSPoint(x: max(4, (bounds.width - tabs.frame.width) / 2), y: 2)
    }

    @objc private func picked(_ sender: NSSegmentedControl) {
        guard let backend, let face else { return }
        Face.setQuiet(face, "selected", .int(sender.selectedSegment + 1))
        backend.layoutTabs(face)
        backend.send("select", face: face, picked: .int(sender.selectedSegment + 1))
        backend.send("change", face: face, picked: .int(sender.selectedSegment + 1))
    }
}

extension AppKitBackend: NSTextFieldDelegate, NSComboBoxDelegate {
    /// The strings a list-like face shows (other values in `data` are payload, as upstream).
    func listItems(_ face: Context) -> [String] {
        guard case .block(let data) = Face.get(face, "data") else { return [] }
        return data.buf.cells[data.head...].compactMap { $0.anyString?.string }
    }

    func selectedIndex(_ face: Context) -> Int {
        if case .integer(let n) = Face.get(face, "selected") { return Int(n) - 1 }
        return -1
    }

    func fraction(_ face: Context) -> Double {
        switch Face.get(face, "data") {
        case .percent(let f), .float(let f): return f
        case .integer(let i): return Double(i)
        default: return 0
        }
    }

    /// Writes user-typed text into `face/text` in place, without firing `on-change*`.
    func storeText(_ face: Context, _ text: String) {
        if case .string(let s) = Face.get(face, "text") {
            s.buf.s = ContiguousArray(text.unicodeScalars.lazy.map { $0.value })
        } else {
            Face.setQuiet(face, "text", .str(text))
        }
    }

    /// Assigns a facet the way Red code would, so `on-change*` and reactions run.
    func assign(_ face: Context, _ name: String, _ value: Value) {
        guard let I = interpreter else { return }
        let i = face.find(Symbols.intern(name))
        guard i >= 0 else { return }
        if case .failed(let text) = I.assignField(face, Int(i), value) { print(text) }
    }

    /// Creates the native view for the widget types beyond window, base, button and text.
    func makeWidget(_ type: String, _ face: Context, _ frame: NSRect, _ handle: Int) -> NSView? {
        switch type {
        case "field":
            let secure: Bool = {
                switch Face.get(face, "flags") {
                case .word(let w): return w.name.lowercased() == "password"
                case .block(let b): return b.buf.cells.contains { $0.anyWord?.name.lowercased() == "password" }
                default: return false
                }
            }()
            let t: NSTextField = secure ? NSSecureTextField(frame: frame) : NSTextField(frame: frame)
            t.delegate = self
            t.tag = handle
            t.target = self
            t.action = #selector(fieldEntered(_:))
            if case .block(let opts) = Face.get(face, "options"), let hint = option(opts, "hint")?.anyString?.string {
                t.placeholderString = hint
            }
            return t
        case "area":
            let a = RedAreaView(frame: frame)
            a.backend = self
            a.face = face
            return a
        case "text-list":
            let l = RedListView(frame: frame)
            l.backend = self
            l.face = face
            return l
        case "drop-list":
            let p = NSPopUpButton(frame: frame, pullsDown: false)
            p.tag = handle
            p.target = self
            p.action = #selector(popUpPicked(_:))
            return p
        case "drop-down":
            let c = NSComboBox(frame: frame)
            c.tag = handle
            c.delegate = self
            c.target = self
            c.action = #selector(fieldEntered(_:))
            return c
        case "slider":
            let s = NSSlider(frame: frame)
            s.minValue = 0
            s.maxValue = 1
            s.isVertical = frame.height > frame.width
            s.tag = handle
            s.target = self
            s.action = #selector(sliderMoved(_:))
            s.isContinuous = true
            return s
        case "progress":
            let p = NSProgressIndicator(frame: frame)
            p.isIndeterminate = false
            p.minValue = 0
            p.maxValue = 1
            p.style = .bar
            return p
        case "scroller":
            let s = NSScroller(frame: frame)
            s.tag = handle
            s.isEnabled = true
            s.knobProportion = 0.2
            s.target = self
            s.action = #selector(scrollerMoved(_:))
            return s
        case "calendar":
            let d = NSDatePicker(frame: frame)
            d.datePickerStyle = .clockAndCalendar
            d.datePickerElements = .yearMonthDay
            d.tag = handle
            d.target = self
            d.action = #selector(datePicked(_:))
            return d
        case "tab-panel":
            let t = RedTabView(frame: frame)
            t.backend = self
            t.face = face
            return t
        default:
            return nil
        }
    }

    func option(_ block: Series, _ key: String) -> Value? {
        let cells = block.buf.cells
        var i = block.head
        while i + 1 < cells.count {
            if let w = cells[i].anyWord, w.name.lowercased() == key { return cells[i + 1] }
            i += 1
        }
        return nil
    }

    /// Pushes facets to the widget types handled here. Returns false for views it does not know.
    func applyWidget(_ face: Context, _ view: NSView) -> Bool {
        let enabled = isEnabled(face)
        switch view {
        case let list as RedListView:
            let items = listItems(face)
            list.updating = true
            if items != list.items {
                list.items = items
                list.table.reloadData()
            }
            let sel = selectedIndex(face)
            if sel >= 0 && sel < items.count {
                if list.table.selectedRow != sel { list.table.selectRowIndexes(IndexSet(integer: sel), byExtendingSelection: false) }
            } else if list.table.selectedRow >= 0 {
                list.table.deselectAll(nil)
            }
            list.updating = false
            list.table.isEnabled = enabled
            return true
        case let area as RedAreaView:
            let a = textAttributes(face)
            area.updating = true
            if area.textView.string != text(face) { area.textView.string = text(face) }
            area.textView.font = a.font
            if let c = a.color { area.textView.textColor = c }
            if let c = color(Face.get(face, "color")) { area.textView.backgroundColor = c }
            area.textView.isEditable = enabled
            area.updating = false
            return true
        case let pop as NSPopUpButton:
            let items = listItems(face)
            if pop.itemTitles != items {
                pop.removeAllItems()
                pop.addItems(withTitles: items)
            }
            let sel = selectedIndex(face)
            if sel >= 0 && sel < items.count { pop.selectItem(at: sel) } else { pop.select(nil) }
            pop.isEnabled = enabled
            return true
        case let combo as NSComboBox:
            let items = listItems(face)
            if (combo.objectValues as? [String] ?? []) != items {
                combo.removeAllItems()
                combo.addItems(withObjectValues: items)
            }
            if combo.stringValue != text(face) { combo.stringValue = text(face) }
            combo.isEnabled = enabled
            return true
        case let slider as NSSlider:
            slider.doubleValue = fraction(face)
            slider.isEnabled = enabled
            return true
        case let progress as NSProgressIndicator:
            progress.doubleValue = fraction(face)
            return true
        case let scroller as NSScroller:
            scroller.doubleValue = fraction(face)
            return true
        case let picker as NSDatePicker:
            if case .date(let d) = Face.get(face, "data") {
                var c = DateComponents()
                c.year = Int(d.year)
                c.month = Int(d.month)
                c.day = Int(d.day)
                if let date = Calendar(identifier: .gregorian).date(from: c) { picker.dateValue = date }
            }
            return true
        case let tabs as RedTabView:
            tabs.setTitles(listItems(face), selected: max(0, selectedIndex(face)))
            tabs.needsDisplay = true
            layoutTabs(face)
            return true
        default:
            return false
        }
    }

    // MARK: Widget actions

    @objc func fieldEntered(_ sender: NSTextField) {
        guard let face = face(forHandle: sender.tag) else { return }
        storeText(face, sender.stringValue)
        send("enter", face: face)
    }

    public func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, let face = face(forHandle: field.tag) else { return }
        storeText(face, field.stringValue)
        send("change", face: face)
    }

    public func controlTextDidBeginEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, let face = face(forHandle: field.tag) else { return }
        send("focus", face: face)
    }

    public func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, let face = face(forHandle: field.tag) else { return }
        storeText(face, field.stringValue)
        send("unfocus", face: face)
    }

    public func comboBoxSelectionDidChange(_ notification: Notification) {
        guard let combo = notification.object as? NSComboBox, let face = face(forHandle: combo.tag) else { return }
        let i = combo.indexOfSelectedItem
        let items = listItems(face)
        guard i >= 0, i < items.count else { return }
        Face.setQuiet(face, "selected", .int(i + 1))
        storeText(face, items[i])
        send("select", face: face, picked: .int(i + 1))
        send("change", face: face, picked: .int(i + 1))
    }

    @objc func popUpPicked(_ sender: NSPopUpButton) {
        guard let face = face(forHandle: sender.tag) else { return }
        let i = sender.indexOfSelectedItem
        Face.setQuiet(face, "selected", i >= 0 ? .int(i + 1) : .none)
        send("select", face: face, picked: .int(i + 1))
        send("change", face: face, picked: .int(i + 1))
    }

    @objc func sliderMoved(_ sender: NSSlider) {
        guard let face = face(forHandle: sender.tag) else { return }
        Face.setQuiet(face, "data", .percent(sender.doubleValue))
        send("change", face: face)
    }

    @objc func scrollerMoved(_ sender: NSScroller) {
        guard let face = face(forHandle: sender.tag) else { return }
        Face.setQuiet(face, "data", .float(sender.doubleValue))
        send("change", face: face)
    }

    @objc func datePicked(_ sender: NSDatePicker) {
        guard let face = face(forHandle: sender.tag) else { return }
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: sender.dateValue)
        Face.setQuiet(face, "data", .date(DateValue(year: c.year ?? 2000, month: c.month ?? 1, day: c.day ?? 1)))
        send("change", face: face)
    }
}
