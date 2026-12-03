import Foundation
import RedCore

/// What a GUI backend provides to Red's own View code (the `system/view/platform` routines).
public protocol ViewBackend: AnyObject {
    var name: String { get }
    /// OS version reported to Red as `system/view/platform/version`.
    var version: Tuple { get }
    /// One entry per display: offset, size in pixels, scale, handle.
    func screens() -> [(x: Int, y: Int, width: Int, height: Int, scale: Double, handle: Int)]
    func currentScreen() -> Int
    /// Creates the native counterpart of a face and returns its handle.
    func makeView(_ I: Interpreter, face: Context, parent: Int) throws(Signal) -> Int
    /// Applies the facets flagged in `face/state/2`.
    func updateView(_ I: Interpreter, face: Context) throws(Signal)
    func destroyView(_ I: Interpreter, face: Context, empty: Bool) throws(Signal)
    func showWindow(_ I: Interpreter, handle: Int)
    func redraw(_ I: Interpreter, face: Context)
    func sizeText(_ I: Interpreter, face: Context, text: String?) -> (width: Double, height: Double)
    func onChangeFacet(_ I: Interpreter, owner: Context, word: Sym, value: Value, action: Sym, new: Value, index: Int, part: Int) throws(Signal)
    /// Runs the event loop; returns true when events were handled.
    func doEvents(_ I: Interpreter, noWait: Bool) throws(Signal) -> Bool
    func exitEventLoop()
    func systemFont() -> (name: String, size: Int)
}

/// Reads and writes facets of a face object by name.
public enum Face {
    private static var cache: [String: Sym] = [:]
    static func sym(_ name: String) -> Sym {
        if let s = cache[name] { return s }
        let s = Symbols.intern(name)
        cache[name] = s
        return s
    }

    public static func get(_ face: Context, _ name: String) -> Value {
        let i = face.find(sym(name))
        return i >= 0 ? face.values[Int(i)] : .none
    }

    /// Sets a facet without firing `on-change*` (what upstream's backends do when they write back).
    public static func setQuiet(_ face: Context, _ name: String, _ v: Value) {
        let i = face.find(sym(name))
        if i >= 0 { face.values[Int(i)] = v }
    }

    public static func type(_ face: Context) -> String {
        get(face, "type").anyWord?.name.lowercased() ?? ""
    }

    /// The native handle stored in `face/state/1`, or nil when the face is not realized.
    public static func handle(_ face: Context) -> Int? {
        guard case .block(let st) = get(face, "state"), st.length >= 1, case .handle(let h) = st.buf.cells[st.head] else {
            return nil
        }
        return h.id
    }

    public static func pane(_ face: Context) -> [Context] {
        guard case .block(let p) = get(face, "pane") else { return [] }
        return p.buf.cells.compactMap { v -> Context? in
            if case .object(let c) = v { return c }
            return nil
        }
    }
}
