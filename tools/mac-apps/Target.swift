// Three small apps for check.py, from one program. Target has one of each thing that a step can meet. Cover lies over
// the whole screen, as the app does that somebody works in. Movie does so in a space of its own, and has another window
// on the desktop. All of them write down what reaches them, and the last two also what comes over them.

import AppKit
import Carbon

/// One JSON object in a line, in a file beside the app.
@MainActor
enum Diary {
    private static let file: FileHandle = {
        let url = Bundle.main.bundleURL.deletingPathExtension().appendingPathExtension("jsonl")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        return try! FileHandle(forWritingTo: url)
    }()

    static func note(_ what: String, _ more: [String: Any] = [:]) {
        var row = more
        row["what"] = what
        row["at"] = ProcessInfo.processInfo.systemUptime
        row["active"] = NSApp.isActive
        row["keyboard"] = NSApp.keyWindow?.title ?? "none"
        file.write(try! JSONSerialization.data(withJSONObject: row, options: .sortedKeys) + Data("\n".utf8))
    }
}

/// Writes down what comes, whatever becomes of it.
final class App: NSApplication {
    private static let told: [NSEvent.EventType] = [
        .leftMouseDown, .leftMouseUp, .rightMouseDown, .otherMouseDown, .keyDown, .flagsChanged, .appKitDefined,
    ]

    override func sendEvent(_ event: NSEvent) {
        if App.told.contains(event.type) {
            let about = [Int(event.type.rawValue), event.type == .appKitDefined ? Int(event.subtype.rawValue) : 0]
            Diary.note("event", ["type": about, "window": event.window?.title ?? "none"])
        }
        super.sendEvent(event)
    }
}

/// It does the work of a tool bar: a button without a target finds the window that has the keyboard.
final class Paper: NSWindow {
    @objc func stamp(_ sender: Any?) { Diary.note("stamped", ["by": sender is NSMenuItem ? "menu" : "button"]) }

    override func becomeKey() {
        super.becomeKey()
        Diary.note("gets the keyboard")
    }
}

func held(_ event: NSEvent) -> [String] {
    let names: [(NSEvent.ModifierFlags, String)] =
        [(.command, "Meta"), (.shift, "Shift"), (.option, "Alt"), (.control, "Control")]
    return names.filter { event.modifierFlags.contains($0.0) }.map(\.1)
}

/// Draws, and tells a screen reader nothing, as a map or a game does.
final class Canvas: NSView {
    static let mark = NSRect(x: 40, y: 60, width: 30, height: 30)
    private var dots: [NSPoint] = []

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func draw(_ dirty: NSRect) {
        NSColor.white.setFill()
        bounds.fill()
        NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1).setFill()
        Canvas.mark.fill()
        NSColor.black.setFill()
        for dot in dots { NSRect(x: dot.x - 2, y: dot.y - 2, width: 4, height: 4).fill() }
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways], owner: self))
        super.updateTrackingAreas()
    }

    private func note(_ what: String, _ event: NSEvent, _ more: [String: Any] = [:]) {
        let at = convert(event.locationInWindow, from: nil)
        Diary.note(what, more.merging(["x": at.x, "y": at.y, "held": held(event)]) { $1 })
        dots.append(at)
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        note("down", event, ["button": "left", "clicks": event.clickCount])
    }
    override func mouseUp(with event: NSEvent) { note("up", event, ["button": "left", "clicks": event.clickCount]) }
    override func mouseDragged(with event: NSEvent) { note("dragged", event) }
    override func mouseMoved(with event: NSEvent) { note("moved", event) }
    override func otherMouseDown(with event: NSEvent) { note("down", event, ["button": "middle", "clicks": 1]) }
    override func scrollWheel(with event: NSEvent) {
        note("scrolled", event, ["right": -event.scrollingDeltaX, "down": -event.scrollingDeltaY])
    }
    override func keyDown(with event: NSEvent) {
        Diary.note("key", ["text": event.characters ?? "", "code": event.keyCode, "held": held(event)])
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        note("down", event, ["button": "right", "clicks": 1])
        let menu = NSMenu()
        for title in ["Paint", "Clear"] {
            menu.addItem(withTitle: title, action: #selector(Things.chosen), keyEquivalent: "")
        }
        return menu
    }
}

/// It says that it takes a text as a whole, and leaves everything as it is. Only keys write in it.
final class KeysOnly: NSTextView {
    override func setAccessibilitySelectedText(_ text: String?) { Diary.note("ignored", ["text": text ?? ""]) }
}

final class Board: NSView {
    override var isFlipped: Bool { true }
}

func patch(_ colour: NSColor, _ frame: NSRect) -> NSView {
    let box = NSBox(frame: frame)
    box.boxType = .custom
    box.borderWidth = 0
    box.fillColor = colour
    return box
}

func noteWhenItFillsTheScreen() {
    NotificationCenter.default.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: nil, queue: .main) {
        _ in MainActor.assumeIsolated { Diary.note("fills the screen") }
    }
}

@MainActor
final class Things: NSObject, NSApplicationDelegate, NSTextFieldDelegate, NSTextViewDelegate, NSTableViewDataSource,
    NSTableViewDelegate, NSMenuDelegate {
    private let board = Board(frame: NSRect(x: 0, y: 0, width: 860, height: 600))
    private let status = NSTextField(labelWithString: "Ready")
    private let table = NSTableView()
    private let spinner = NSProgressIndicator(frame: NSRect(x: 200, y: 341, width: 24, height: 24))
    private let popover = NSPopover()
    private var windows: [NSWindow] = []

    // -- What is in the window.

    @discardableResult
    private func button(_ title: String, _ frame: NSRect, _ action: Selector, on place: NSView? = nil) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.frame = frame
        (place ?? board).addSubview(button)
        button.isEnabled = title != "Locked"
        return button
    }

    private func field(_ name: String, _ frame: NSRect, on place: NSView? = nil, secret: Bool = false) {
        let field = secret ? NSSecureTextField(frame: frame) : NSTextField(frame: frame)
        field.setAccessibilityLabel(name)
        field.identifier = NSUserInterfaceItemIdentifier(name)
        field.delegate = self
        (place ?? board).addSubview(field)
    }

    private func notes(_ frame: NSRect) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = frame
        let text = scroll.documentView as! NSTextView
        text.string = "Slow bread"
        text.setAccessibilityLabel("Notes")
        text.delegate = self
        return scroll
    }

    private func keysOnly(_ frame: NSRect) -> NSTextView {
        let text = KeysOnly(frame: frame)
        text.setAccessibilityLabel("Keys only")
        text.delegate = self
        return text
    }

    @discardableResult
    private func window(_ title: String, _ content: NSView, at place: NSPoint = NSPoint(x: 60, y: 60)) -> NSWindow {
        let window = Paper(contentRect: NSRect(origin: place, size: content.frame.size),
                           styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = title
        window.contentView = content
        window.orderFront(nil)
        windows.append(window)
        return window
    }

    private func fillBoard() {
        for (name, y) in [("Name", 20.0), ("Secret", 54.0)] {
            field(name, NSRect(x: 90, y: y, width: 210, height: 24), secret: name == "Secret")
        }
        board.addSubview(notes(NSRect(x: 20, y: 88, width: 280, height: 120)))
        button("Save", NSRect(x: 20, y: 218, width: 80, height: 30), #selector(save))
        button("Locked", NSRect(x: 110, y: 218, width: 80, height: 30), #selector(pressed))
        let loud = NSButton(checkboxWithTitle: "Loud", target: self, action: #selector(pressed))
        loud.frame = NSRect(x: 200, y: 218, width: 100, height: 30)
        let size = NSPopUpButton(frame: NSRect(x: 20, y: 258, width: 130, height: 28))
        size.addItems(withTitles: ["Small", "Medium", "Large"])
        size.setAccessibilityLabel("Size")
        size.target = self
        size.action = #selector(sized)
        let volume = NSSlider(value: 10, minValue: 0, maxValue: 100, target: self, action: #selector(turned))
        volume.frame = NSRect(x: 160, y: 258, width: 140, height: 28)
        volume.setAccessibilityLabel("Volume")
        button("Sheet…", NSRect(x: 20, y: 298, width: 90, height: 30), #selector(openSheet))
        button("Popover…", NSRect(x: 115, y: 298, width: 100, height: 30), #selector(openPopover))
        button("Second…", NSRect(x: 220, y: 298, width: 90, height: 30), #selector(openSecond))
        button("Ask…", NSRect(x: 20, y: 338, width: 80, height: 30), #selector(ask))
        button("Spin", NSRect(x: 115, y: 338, width: 80, height: 30), #selector(spin))
        button("Korean", NSRect(x: 230, y: 338, width: 80, height: 30), #selector(changeKeyboard))
        button("Tab…", NSRect(x: 20, y: 418, width: 80, height: 30), #selector(openTab))
        button("Edge…", NSRect(x: 115, y: 418, width: 80, height: 30), #selector(openEdge))
        button("Front", NSRect(x: 210, y: 418, width: 80, height: 30), #selector(comeUp))
        button("French", NSRect(x: 20, y: 458, width: 80, height: 30), #selector(changeKeyboard))
        button("American", NSRect(x: 210, y: 458, width: 100, height: 30), #selector(changeKeyboard))
        button("Stamp", NSRect(x: 115, y: 458, width: 80, height: 30), #selector(Paper.stamp)).target = nil
        let choices = NSComboBox(frame: NSRect(x: 20, y: 500, width: 200, height: 26))
        choices.addItems(withObjectValues: ["Rye", "Oat", "Spelt"])
        choices.setAccessibilityLabel("Choices")
        // Above lies over the middle of Below.
        button("Below", NSRect(x: 230, y: 498, width: 80, height: 30), #selector(pressed))
        button("Above", NSRect(x: 250, y: 494, width: 40, height: 38), #selector(pressed))
        button("Link", NSRect(x: 20, y: 538, width: 80, height: 30), #selector(openAnotherApp))
        button("Alert…", NSRect(x: 115, y: 538, width: 80, height: 30), #selector(ask))
        button("Busy…", NSRect(x: 210, y: 538, width: 80, height: 30), #selector(openAndWork))
        board.addSubview(keysOnly(NSRect(x: 20, y: 574, width: 280, height: 20)))
        spinner.style = .spinning
        status.frame = NSRect(x: 20, y: 378, width: 290, height: 24)
        let rows = NSScrollView(frame: NSRect(x: 330, y: 20, width: 240, height: 560))
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("row")))
        table.headerView = nil
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(opened)
        table.setAccessibilityLabel("Rows")
        rows.documentView = table
        rows.hasVerticalScroller = true
        let canvas = Canvas(frame: NSRect(x: 590, y: 20, width: 250, height: 560))
        [loud, size, volume, spinner, status, rows, canvas, choices].forEach(board.addSubview)
    }

    func numberOfRows(in table: NSTableView) -> Int { 300 }
    func tableView(_ table: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        NSTextField(labelWithString: "Row \(row + 1)")
    }

    // -- What a press does.

    @objc func pressed(_ sender: NSButton) { Diary.note("pressed", ["name": sender.title, "on": sender.state == .on]) }
    @objc func save(_ sender: NSButton) {
        pressed(sender)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self.status.stringValue = "Saved" }
    }
    @objc func sized(_ sender: NSPopUpButton) { Diary.note("sized", ["name": sender.titleOfSelectedItem ?? ""]) }
    @objc func turned(_ sender: NSSlider) { Diary.note("turned", ["to": sender.doubleValue]) }
    @objc func opened(_ sender: NSTableView) { Diary.note("opened", ["row": sender.clickedRow + 1]) }
    @objc func chosen(_ sender: NSMenuItem) {
        sender.state = sender.state == .on ? .off : .on
        Diary.note("chosen", ["name": sender.title])
    }

    @objc func openSheet(_ sender: NSButton) {
        let content = Board(frame: NSRect(x: 0, y: 0, width: 320, height: 160))
        let green = NSColor(srgbRed: 0, green: 0.8, blue: 0, alpha: 1)
        content.addSubview(patch(green, NSRect(x: 20, y: 100, width: 40, height: 40)))
        field("Reason", NSRect(x: 20, y: 20, width: 280, height: 24), on: content)
        button("Send", NSRect(x: 220, y: 110, width: 80, height: 30), #selector(endSheet), on: content)
        let sheet = NSWindow(contentRect: content.frame, styleMask: .titled, backing: .buffered, defer: false)
        sheet.contentView = content
        windows[0].beginSheet(sheet)
    }
    @objc func endSheet(_ sender: NSButton) {
        pressed(sender)
        windows[0].endSheet(sender.window!)
    }

    @objc func openPopover(_ sender: NSButton) {
        let content = Board(frame: NSRect(x: 0, y: 0, width: 180, height: 110))
        let blue = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
        content.addSubview(patch(blue, NSRect(x: 20, y: 60, width: 30, height: 30)))
        button("Inside", NSRect(x: 20, y: 20, width: 90, height: 30), #selector(pressed), on: content)
        popover.contentViewController = NSViewController()
        popover.contentViewController!.view = content
        popover.contentSize = content.frame.size
        popover.behavior = .transient
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxX)
    }

    private lazy var details: NSWindow = {
        let content = Board(frame: NSRect(x: 0, y: 0, width: 360, height: 120))
        field("Detail", NSRect(x: 20, y: 20, width: 320, height: 24), on: content)
        return window("Details", content, at: NSPoint(x: 300, y: 300))
    }()
    /// The same window every time. While it is closed the app keeps it.
    @objc func openSecond(_ sender: NSButton) {
        details.makeKeyAndOrderFront(nil)
        [windows[0], details].forEach(noteBar)
    }

    /// Where somebody can click to go to the window, in points from the top left of the screen.
    private func noteBar(_ window: NSWindow) {
        let screen = NSScreen.screens[0].frame
        let right = min(window.frame.maxX, screen.maxX) - 60, top = screen.maxY - window.frame.maxY + 14
        Diary.note("bar", ["name": window.title, "x": Double(right), "y": Double(top)])
    }

    /// As a chat does that has much to lay out: its window is there, and the app answers nobody for some seconds.
    @objc func openAndWork(_ sender: NSButton) {
        openSecond(sender)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { Thread.sleep(forTimeInterval: 5) }
    }

    @objc func openTab(_ sender: NSButton) {
        let content = Board(frame: board.frame)
        field("Other", NSRect(x: 20, y: 20, width: 320, height: 24), on: content)
        let tab = window("More", content)
        windows[0].addTabbedWindow(tab, ordered: .above)
        tab.makeKeyAndOrderFront(nil)
    }

    /// Its button is beyond the edge of the screen.
    @objc func openEdge(_ sender: NSButton) {
        let content = Board(frame: NSRect(x: 0, y: 0, width: 360, height: 80))
        button("Far", NSRect(x: 260, y: 20, width: 80, height: 30), #selector(pressed), on: content)
        let screen = NSScreen.main!.frame
        let edge = window("Edge", content, at: NSPoint(x: screen.maxX - 200, y: 200))
        Diary.note("edge", ["window": NSStringFromRect(edge.frame), "screen": NSStringFromRect(screen)])
        noteBar(edge)
    }

    /// As an app does that wants to be looked at.
    @objc func comeUp(_ sender: NSButton) {
        pressed(sender)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// As a link does that belongs to another app.
    @objc func openAnotherApp(_ sender: NSButton) {
        pressed(sender)
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Calculator.app"))
    }

    /// Nothing else of the app answers before somebody has.
    @objc func ask(_ sender: NSButton) {
        if sender.title == "Alert…" { NSApp.activate(ignoringOtherApps: true) }
        let alert = NSAlert()
        alert.messageText = "Throw it away?"
        alert.addButton(withTitle: "Throw away")
        alert.addButton(withTitle: "Keep")
        Diary.note("answered", ["name": alert.runModal() == .alertFirstButtonReturn ? "Throw away" : "Keep"])
    }

    /// Nobody sees the spinner turn while another window is over it, and then it does not. A text goes on. All of its
    /// digits change, because so little as one of them is taken for a caret.
    @objc func spin(_ sender: NSButton) {
        spinner.startAnimation(nil)
        Timer.scheduledTimer(timeInterval: 0.1, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
    }
    @objc func tick() { status.stringValue = "\(Int(ProcessInfo.processInfo.systemUptime * 10) * 1_111)" }

    private func id(of source: TISInputSource) -> String {
        Unmanaged<CFString>.fromOpaque(TISGetInputSourceProperty(source, kTISPropertyInputSourceID)!)
            .takeUnretainedValue() as String
    }
    private func keyboard() -> String { id(of: TISCopyCurrentKeyboardInputSource().takeRetainedValue()) }

    private static let keyboards = [
        "American": "com.apple.keylayout.US", "French": "com.apple.keylayout.French",
        "Korean": "com.apple.inputmethod.Korean.2SetKorean",
    ]
    @objc func changeKeyboard(_ sender: NSButton) {
        let wanted = Things.keyboards[sender.title]!
        let all = TISCreateInputSourceList(nil, true)?.takeRetainedValue() as? [TISInputSource] ?? []
        // An input method has to be there before one of its modes can be.
        let needed = all.filter { wanted.hasPrefix(id(of: $0)) }
        for source in needed.sorted(by: { id(of: $0).count < id(of: $1).count }) {
            TISEnableInputSource(source)
            TISSelectInputSource(source)
        }
        Diary.note("input source", ["name": keyboard()])
    }

    // -- What is written.

    func controlTextDidChange(_ change: Notification) {
        let field = change.object as! NSTextField
        Diary.note("text", ["name": field.identifier!.rawValue, "holds": field.stringValue])
    }
    func textDidChange(_ change: Notification) {
        let text = change.object as! NSTextView
        Diary.note("text", ["name": text.accessibilityLabel()!, "holds": text.string])
    }

    // -- Menus.

    private func menu(_ title: String, _ items: [(String, Selector, String)]) -> NSMenuItem {
        let menu = NSMenu(title: title)
        for (name, action, key) in items { menu.addItem(withTitle: name, action: action, keyEquivalent: key) }
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(withTitle: "Yesterday", action: #selector(chosen), keyEquivalent: "")
    }

    private func menuBar() -> NSMenu {
        let bar = NSMenu()
        let format = menu("Format", [])
        format.submenu!.addItem(menu("Font", [("Bold", #selector(chosen), "b")]))
        let recent = menu("Recent", [])
        recent.submenu!.delegate = self
        bar.items = [
            menu("Target", [("Quit Target", #selector(NSApplication.terminate), "q")]),
            menu("File", [("Export…", #selector(chosen), "e"), ("Stamp", #selector(Paper.stamp), "t"),
                          ("Close", #selector(NSWindow.performClose), "w")]),
            menu("Edit", [("Copy", #selector(NSText.copy(_:)), "c"), ("Paste", #selector(NSText.paste), "v"),
                          ("Select All", #selector(NSText.selectAll), "a")]),
            format, recent,
        ]
        return bar
    }

    // -- The app.

    func applicationWillFinishLaunching(_ start: Notification) { NSApp.mainMenu = menuBar() }

    func applicationDidFinishLaunching(_ start: Notification) {
        fillBoard()
        window("Things", board)
        noteWhenItFillsTheScreen()
        Diary.note("started")
    }

    func applicationDidBecomeActive(_ change: Notification) { Diary.note("came to the front") }
    func applicationDidResignActive(_ change: Notification) { Diary.note("went to the back") }
}

@MainActor
final class Cover: NSObject, NSApplicationDelegate {
    private let fillsTheScreen = Bundle.main.bundleURL.lastPathComponent == "Movie.app"
    private var windows: [NSWindow] = []
    private var over: [Int: TimeInterval] = [:]
    private var shows = false

    /// Whether the space of whoever works here shows, and each window of another app that comes over their screen, and
    /// when it is gone again.
    @objc func look() {
        if windows[0].isOnActiveSpace != shows {
            shows.toggle()
            Diary.note("its space shows", ["now": shows])
        }
        let above = CGWindowListCopyWindowInfo(.optionOnScreenAboveWindow, CGWindowID(windows[0].windowNumber))
        let now = ProcessInfo.processInfo.systemUptime
        var seen: Set<Int> = []
        for window in above as? [[String: Any]] ?? [] {
            guard let number = window[kCGWindowNumber as String] as? Int,
                  window[kCGWindowOwnerPID as String] as? pid_t != getpid() else { continue }
            seen.insert(number)
            guard over[number] == nil else { continue }
            over[number] = now
            let owner = window[kCGWindowOwnerName as String] as? String ?? ""
            Diary.note("covered", ["by": owner, "layer": window[kCGWindowLayer as String] as? Int ?? 0, "window": number])
        }
        for (number, since) in over where !seen.contains(number) {
            Diary.note("uncovered", ["window": number, "after": now - since])
            over[number] = nil
        }
    }

    @objc func anotherSpace(_ change: Notification) { Diary.note("another space") }

    func applicationDidFinishLaunching(_ start: Notification) {
        let screen = NSScreen.main!.frame
        let field = NSTextField(frame: NSRect(x: 40, y: 40, width: 300, height: 24))
        // Lies over a corner of the canvas of Target, that of Cover also when Target is in front.
        let corner = NSRect(x: 60 + 590 + 190, y: 60 + 20, width: 60, height: 60)
        for (frame, level) in [(screen, NSWindow.Level.normal), (corner, fillsTheScreen ? .normal : .floating)] {
            let window = NSWindow(contentRect: frame, styleMask: .titled, backing: .buffered, defer: false)
            window.backgroundColor = NSColor(srgbRed: 0.3, green: 0.3, blue: 0.4, alpha: 1)
            window.level = level
            window.orderFront(nil)
            windows.append(window)
        }
        windows[0].contentView!.addSubview(field)
        windows[0].makeKeyAndOrderFront(nil)
        windows[0].makeFirstResponder(field)
        NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown, .scrollWheel]) { event in
            Diary.note("input", ["type": Int(event.type.rawValue)])
            return event
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(anotherSpace), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        NSApp.activate()
        Timer.scheduledTimer(timeInterval: 0.03, target: self, selector: #selector(look), userInfo: nil, repeats: true)
        Diary.note("put up")
        noteWhenItFillsTheScreen()
        if fillsTheScreen {
            windows[0].styleMask.insert(.resizable)
            windows[0].collectionBehavior = .fullScreenPrimary
            windows[0].toggleFullScreen(nil)
        }
    }

    /// Whoever opens it again wants it over everything, also when it is in front already. The other window of Movie
    /// would bring the desktop.
    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool {
        windows.prefix(fillsTheScreen ? 1 : windows.count).forEach { $0.orderFrontRegardless() }
        Diary.note("put up")
        return false
    }

    func applicationDidBecomeActive(_ change: Notification) { Diary.note("came to the front") }
    func applicationDidResignActive(_ change: Notification) { Diary.note("went to the back") }
}

@main
enum Program {
    @MainActor static func main() {
        // The first that asks for the app says of which class it is, so nothing comes before this.
        let app = App.shared
        let isTarget = Bundle.main.bundleURL.lastPathComponent == "Target.app"
        let owner: any NSApplicationDelegate = isTarget ? Things() : Cover()
        app.delegate = owner
        app.setActivationPolicy(.regular)
        withExtendedLifetime(owner) { app.run() }
    }
}
