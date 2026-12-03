/// Non-local exits. Payloads (the returned or thrown value, the error object) are parked on the
/// interpreter so that throwing stays cheap.
public enum Signal: Error, Sendable {
    case breakLoop
    case continueLoop
    case returnFn
    case exitFn
    case thrown
    case error
    case halt
    case quit
}
