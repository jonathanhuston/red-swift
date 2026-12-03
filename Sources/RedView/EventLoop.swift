import AppKit

/// Why a call to `EventLoop.run` returned.
public enum LoopExit: Sendable {
    /// A quit message arrived (a window that owned the loop was destroyed).
    case quit
    /// Another thread asked the main thread to wake up (the REPL has a line ready).
    case wake
    /// A no-wait pass finished.
    case idle
}

/// The AppKit event loop, driven by hand the way Red's macOS backend does it: `view` runs a nested
/// loop that ends when a quit message is posted, and `do-events/no-wait` runs a single pass.
public enum EventLoop {
    private static var app: NSApplication?
    private static var launched = false
    private static let quitCode = 0x5244_5154  // "RDQT"
    private static let wakeCode = 0x5244_574B  // "RDWK"

    /// Creates the application object on first use. Plain scripts never call this, so they stay
    /// terminal-only; the Dock icon appears only once `regular` is requested (first window).
    @discardableResult
    public static func ensureApp(regular: Bool) -> NSApplication {
        let a = app ?? NSApplication.shared
        if app == nil {
            app = a
            a.setActivationPolicy(.prohibited)
        }
        if regular && a.activationPolicy() != .regular {
            a.setActivationPolicy(.regular)
            installMenu(a)
        }
        if !launched {
            launched = true
            a.finishLaunching()
        }
        return a
    }

    private static func installMenu(_ a: NSApplication) {
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit Red", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        a.mainMenu = main
    }

    private static func post(_ code: Int) {
        guard let e = NSEvent.otherEvent(
            with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, subtype: 0, data1: code, data2: 0)
        else { return }
        (app ?? NSApplication.shared).postEvent(e, atStart: false)
    }

    /// Ends the innermost running loop.
    public static func postQuit() { post(quitCode) }

    /// Wakes the main thread's loop from any thread.
    public nonisolated static func wake() {
        DispatchQueue.main.async { post(wakeCode) }
    }

    /// Runs the loop until a quit message (or, with `stopOnWake`, a wake message) arrives.
    /// With `noWait`, handles what is already queued for one pass and returns.
    @discardableResult
    public static func run(noWait: Bool, stopOnWake: Bool = false, activate: Bool = false) -> LoopExit {
        let a = ensureApp(regular: false)
        if activate { a.activate(ignoringOtherApps: true) }
        while true {
            var exit: LoopExit?
            autoreleasepool {
                let event = a.nextEvent(
                    matching: .any, until: noWait ? .distantPast : .distantFuture, inMode: .default, dequeue: true)
                if let event {
                    if event.type == .applicationDefined && event.data1 == quitCode {
                        exit = .quit
                    } else if event.type == .applicationDefined && event.data1 == wakeCode {
                        if stopOnWake { exit = .wake }
                    } else {
                        a.sendEvent(event)
                    }
                    a.updateWindows()
                }
            }
            if let exit { return exit }
            if noWait { return .idle }
        }
    }
}

/// Hands lines from the stdin reader thread to the main thread.
public nonisolated final class LineMailbox: @unchecked Sendable {
    public enum Item: Sendable, Equatable {
        case line(String)
        /// Ctrl-C at the prompt: drop what was typed so far.
        case interrupted
        case endOfInput
    }

    private let lock = NSLock()
    private var items: [Item] = []
    public init() {}

    public func put(_ item: Item) {
        lock.lock()
        items.append(item)
        lock.unlock()
    }

    /// The oldest waiting item, or nil when nothing is waiting.
    public func take() -> Item? {
        lock.lock()
        defer { lock.unlock() }
        if items.isEmpty { return nil }
        return items.removeFirst()
    }
}
