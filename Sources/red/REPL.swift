import CEditLine
import Foundation
import RedCore
import RedView

/// The interactive console. A reader thread owns the terminal (line editing and history through
/// libedit) and hands each line to the main thread, which keeps the AppKit event loop turning
/// while it waits, so windows opened with `view/no-wait` stay responsive at the prompt.
final class REPL {
    let I: Interpreter
    private let mailbox = LineMailbox()
    private let ready = DispatchSemaphore(value: 0)
    /// The prompt the reader should show next (">> " or a continuation prompt).
    private let promptBox = PromptBox()

    init(_ I: Interpreter) { self.I = I }

    private nonisolated final class PromptBox: @unchecked Sendable {
        private let lock = NSLock()
        private var text = ">> "
        func set(_ s: String) {
            lock.lock()
            text = s
            lock.unlock()
        }
        func get() -> String {
            lock.lock()
            defer { lock.unlock() }
            return text
        }
    }

    func run() {
        // Ctrl-C stops a running evaluation and returns to the prompt
        signal(SIGINT) { _ in Interpreter.haltRequested = true }
        print("--== Red (red-swift) ==--")
        print("Type HELP for starting information.\n")
        let mailbox = self.mailbox
        let ready = self.ready
        let promptBox = self.promptBox
        Thread.detachNewThread {
            while true {
                ready.wait()
                guard let raw = readline(promptBox.get()) else {
                    mailbox.put(.endOfInput)
                    EventLoop.wake()
                    return
                }
                let line = String(cString: raw)
                if !line.trimmingCharacters(in: .whitespaces).isEmpty { add_history(raw) }
                free(raw)
                mailbox.put(.line(line))
                EventLoop.wake()
            }
        }

        var pending = ""
        while true {
            promptBox.set(pending.isEmpty ? ">> " : continuationPrompt(pending))
            ready.signal()
            var item: LineMailbox.Item?
            while item == nil {
                // windows keep working while the prompt waits
                _ = EventLoop.run(noWait: false, stopOnWake: true)
                item = mailbox.take()
            }
            guard case .line(let line) = item! else {
                print("")
                return
            }
            pending += pending.isEmpty ? line : "\n" + line
            if needsMore(pending) { continue }
            let code = pending
            pending = ""
            if code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            Interpreter.haltRequested = false
            switch I.execute(code) {
            case .value(let v):
                var size = winsize()
                let columns = ioctl(STDOUT_FILENO, TIOCGWINSZ, &size) == 0 && size.ws_col > 0 ? Int(size.ws_col) : 80
                if let text = I.resultLine(v, width: columns) { print(text) }
            case .failed(let text):
                print(text)
            case .quit(let status):
                exit(status)
            case .halted:
                print("(halted)")
            }
        }
    }

    /// True while a bracket, brace or string opened in the input is still open.
    private func needsMore(_ text: String) -> Bool {
        do {
            _ = try Lexer(text).scanAll()
            return false
        } catch {
            return error.kind == .missing && ["]", ")", "}"].contains(error.what)
        }
    }

    /// Upstream shows the open delimiter and four spaces while more input is needed.
    private func continuationPrompt(_ text: String) -> String {
        do {
            _ = try Lexer(text).scanAll()
        } catch {
            switch error.what {
            case "]": return "[    "
            case ")": return "(    "
            case "}": return "{    "
            default: break
            }
        }
        return "     "
    }
}
