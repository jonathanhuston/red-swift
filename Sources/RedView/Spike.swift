import AppKit

/// Milestone M0 check of the event-loop design: a window opened from a plain command-line
/// process, a timer, a line arriving from another thread, and a clean exit when the window closes.
public enum Spike {
    private final class State {
        var ticks = 0
        var clicks = 0
    }

    private final class Clicker: NSObject {
        let state: State
        init(_ state: State) { self.state = state }
        @objc func clicked(_ sender: Any?) {
            state.clicks += 1
            print("click \(state.clicks)")
        }
    }

    /// Returns the lines printed, so a test or the CLI can check them.
    public static func run(seconds: Double) -> [String] {
        var log: [String] = []
        EventLoop.ensureApp(regular: true)
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 260, height: 110),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.title = "Red spike"
        let state = State()
        let clicker = Clicker(state)
        let label = NSTextField(labelWithString: "ticks: 0")
        label.frame = NSRect(x: 20, y: 60, width: 220, height: 24)
        let button = NSButton(title: "Click", target: clicker, action: #selector(Clicker.clicked(_:)))
        button.frame = NSRect(x: 20, y: 16, width: 100, height: 32)
        win.contentView?.addSubview(label)
        win.contentView?.addSubview(button)
        win.center()
        win.makeKeyAndOrderFront(nil)

        let ticker = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated {
                state.ticks += 1
                label.stringValue = "ticks: \(state.ticks)"
            }
        }
        Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { _ in
            MainActor.assumeIsolated {
                win.close()
                EventLoop.postQuit()
            }
        }
        let box = LineMailbox()
        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: 0.3)
            box.put(.line("print 1 + 2"))
            EventLoop.wake()
        }

        // a nested no-wait pass before the blocking loop, as `do-events/no-wait` does
        log.append("no-wait pass: \(EventLoop.run(noWait: true))")
        var running = true
        while running {
            switch EventLoop.run(noWait: false, stopOnWake: true, activate: true) {
            case .wake:
                while let item = box.take() { log.append("from reader thread: \(item)") }
            case .quit, .idle:
                running = false
            }
        }
        ticker.invalidate()
        log.append("loop exited, window visible: \(win.isVisible), ticks > 3: \(state.ticks > 3)")
        return log
    }
}
