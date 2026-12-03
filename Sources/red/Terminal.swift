import Foundation
import RedCore

/// The console's terminal: raw mode while a line is being edited, and the byte-level reading
/// and writing the line editor needs. Used from the console's terminal thread.
nonisolated enum Terminal {
    /// The settings to go back to, and whether raw mode is on. Also read by `atexit` and by
    /// signal handlers, which is why they are plain globals.
    nonisolated(unsafe) private static var saved = termios()
    nonisolated(unsafe) private static var raw = false
    nonisolated(unsafe) private static var hooked = false

    /// Line editing needs a real terminal at both ends.
    static var interactive: Bool {
        isatty(STDIN_FILENO) == 1 && isatty(STDOUT_FILENO) == 1 && ProcessInfo.processInfo.environment["TERM"] != "dumb"
    }

    /// Colour is on unless NO_COLOR is set (https://no-color.org).
    static var colours: Bool {
        interactive && (ProcessInfo.processInfo.environment["NO_COLOR"] ?? "").isEmpty
    }

    static var columns: Int {
        var size = winsize()
        return ioctl(STDOUT_FILENO, TIOCGWINSZ, &size) == 0 && size.ws_col > 0 ? Int(size.ws_col) : 80
    }

    /// Keys arrive one at a time and unechoed, and Ctrl-C, Ctrl-Z and friends come as bytes.
    /// Output processing stays on, so "\n" still starts a new line for anything printed meanwhile.
    static func enterRaw() {
        guard !raw, tcgetattr(STDIN_FILENO, &saved) == 0 else { return }
        if !hooked {
            hooked = true
            // however the process ends, the shell must get its terminal back
            atexit { Terminal.leaveRaw() }
            for sig in [SIGTERM, SIGHUP, SIGQUIT, SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGFPE] {
                signal(sig) { sig in
                    Terminal.leaveRaw()
                    signal(sig, SIG_DFL)
                    raise(sig)
                }
            }
        }
        var mode = saved
        mode.c_lflag &= ~tcflag_t(ICANON | ECHO | ISIG | IEXTEN)
        mode.c_iflag &= ~tcflag_t(IXON | ICRNL | INLCR | ISTRIP)
        withUnsafeMutableBytes(of: &mode.c_cc) { cc in
            cc[Int(VMIN)] = 1
            cc[Int(VTIME)] = 0
        }
        if tcsetattr(STDIN_FILENO, TCSADRAIN, &mode) == 0 { raw = true }
    }

    static func leaveRaw() {
        guard raw else { return }
        raw = false
        tcsetattr(STDIN_FILENO, TCSANOW, &saved)
    }

    static func io() -> LineEditor.IO {
        LineEditor.IO(
            read: {
                var byte: UInt8 = 0
                while true {
                    let n = Darwin.read(STDIN_FILENO, &byte, 1)
                    if n == 1 { return byte }
                    if n < 0, errno == EINTR { continue }
                    return nil
                }
            },
            pending: {
                var p = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
                return poll(&p, 1, 0) > 0
            },
            write: { text in
                fputs(text, stdout)
                fflush(stdout)
            },
            columns: { Terminal.columns },
            suspend: {
                // Ctrl-Z: hand the terminal back, stop, and take it again when continued
                Terminal.leaveRaw()
                kill(getpid(), SIGTSTP)
                Terminal.enterRaw()
            })
    }
}
