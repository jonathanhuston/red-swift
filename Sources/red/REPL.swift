import Foundation
import RedCore
import RedView

/// The interactive console. A terminal thread owns the keyboard (line editing, history and
/// syntax colouring, through `LineEditor`) and hands each line to the main thread, which keeps
/// the AppKit event loop turning while it waits, so windows opened with `view/no-wait` stay
/// responsive at the prompt.
final class REPL {
    let I: Interpreter
    private let mailbox = LineMailbox()
    private let ready = DispatchSemaphore(value: 0)
    private let shared = Shared()

    init(_ I: Interpreter) { self.I = I }

    /// What the terminal thread needs from the main thread for the next line.
    private nonisolated final class Shared: @unchecked Sendable {
        private let lock = NSLock()
        private var prompt = ">> "
        private var context = ""
        private var words = WordClasses.basic

        func set(prompt: String, context: String) {
            lock.lock()
            self.prompt = prompt
            self.context = context
            lock.unlock()
        }

        func set(words: WordClasses) {
            lock.lock()
            self.words = words
            lock.unlock()
        }

        /// The prompt to show, the lines already typed for this expression, and the words
        /// known to be functions or datatypes.
        func get() -> (prompt: String, context: String, words: WordClasses) {
            lock.lock()
            defer { lock.unlock() }
            return (prompt, context, words)
        }
    }

    func run() {
        // Ctrl-C stops a running evaluation and returns to the prompt
        signal(SIGINT) { _ in Interpreter.haltRequested = true }
        print("--== Red (red-swift) ==--")
        print("Type HELP for starting information.\n")
        let mailbox = self.mailbox
        let ready = self.ready
        let shared = self.shared
        let colours = Terminal.colours
        shared.set(words: I.wordClasses())
        Thread.detachNewThread {
            let editor = Terminal.interactive ? LineEditor(io: Terminal.io()) : nil
            while true {
                ready.wait()
                let next = shared.get()
                var item = LineMailbox.Item.endOfInput
                if let editor {
                    // the terminal is in raw mode only while a line is being typed: a running
                    // script gets the usual terminal, with Ctrl-C as a signal
                    Terminal.enterRaw()
                    let paint: ((String) -> String)? =
                        colours ? { SyntaxHighlighter.paint($0, after: next.context, words: next.words) } : nil
                    switch editor.readLine(prompt: next.prompt, paint: paint) {
                    case .line(let line): item = .line(line)
                    case .interrupted:
                        // also stops a window's event handler that is running away at the prompt
                        Interpreter.haltRequested = true
                        item = .interrupted
                    case .endOfInput: item = .endOfInput
                    }
                    Terminal.leaveRaw()
                } else {
                    // input from a pipe or file, or output to one: plain lines
                    if isatty(STDIN_FILENO) == 1 {
                        print(next.prompt, terminator: "")
                        fflush(stdout)
                    }
                    if let line = Swift.readLine(strippingNewline: true) { item = .line(line) }
                }
                mailbox.put(item)
                EventLoop.wake()
                if item == .endOfInput { return }
            }
        }

        var pending = ""
        while true {
            shared.set(prompt: pending.isEmpty ? ">> " : continuationPrompt(pending), context: pending)
            ready.signal()
            var item: LineMailbox.Item?
            while item == nil {
                // windows keep working while the prompt waits
                _ = EventLoop.run(noWait: false, stopOnWake: true)
                item = mailbox.take()
            }
            let line: String
            switch item! {
            case .line(let text): line = text
            case .interrupted:
                // Ctrl-C at the prompt: forget the unfinished expression
                pending = ""
                Interpreter.haltRequested = false
                ViewBoot.appKit?.clearHalt()
                continue
            case .endOfInput:
                print("")
                return
            }
            pending += pending.isEmpty ? line : "\n" + line
            if needsMore(pending) { continue }
            let code = pending
            pending = ""
            if code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            Interpreter.haltRequested = false
            let outcome = I.execute(code)
            // what was just defined colours the next line
            shared.set(words: I.wordClasses())
            switch outcome {
            case .value(let v):
                if let text = I.resultLine(v, width: Terminal.columns) {
                    print(colours ? "== " + SyntaxHighlighter.paint(String(text.dropFirst(3)), words: shared.get().words) : text)
                }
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
