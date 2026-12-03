import Foundation
import RedCore

/// The headless backend, mirroring upstream's modules/view/backends/test: dummy handles, a
/// 2000x1000 screen, 1x1 text, and no event loop. Layout and actor logic run exactly as with a
/// real backend, which makes upstream's View test files usable here.
public final class TestBackend: ViewBackend {
    public let name = "test"
    public let version = Tuple([0, 0, 0])
    private var nextHandle = 1

    public init() {}

    public func screens() -> [(x: Int, y: Int, width: Int, height: Int, scale: Double, handle: Int)] {
        [(0, 0, 2000, 1000, 1.0, 0x7E57)]
    }
    public func currentScreen() -> Int { 0x7E57 }

    public func makeView(_ I: Interpreter, face: Context, parent: Int) throws(Signal) -> Int {
        nextHandle += 1
        return nextHandle
    }

    public func updateView(_ I: Interpreter, face: Context) throws(Signal) {
        // nothing to draw: just mark every facet as up to date
        if case .block(let st) = Face.get(face, "state"), st.length >= 2 { st.buf.cells[st.head + 1] = .integer(0) }
    }

    public func destroyView(_ I: Interpreter, face: Context, empty: Bool) throws(Signal) {
        for child in Face.pane(face) { try destroyView(I, face: child, empty: empty) }
        Face.setQuiet(face, "state", .none)
    }

    public func showWindow(_ I: Interpreter, handle: Int) {}
    public func redraw(_ I: Interpreter, face: Context) {}
    public func sizeText(_ I: Interpreter, face: Context, text: String?) -> (width: Double, height: Double) { (1, 1) }
    public func onChangeFacet(
        _ I: Interpreter, owner: Context, word: Sym, value: Value, action: Sym, new: Value, index: Int, part: Int
    ) throws(Signal) {}
    public func doEvents(_ I: Interpreter, noWait: Bool) throws(Signal) -> Bool { true }
    public func exitEventLoop() {}
    public func systemFont() -> (name: String, size: Int) { ("Helvetica", 10) }
}
