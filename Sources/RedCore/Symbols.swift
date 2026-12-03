/// Interned word spellings. Every distinct spelling gets an id; `canon` maps an id to the id of
/// its lower-cased spelling, which is what contexts and `=` compare (Red words are case-insensitive).
public typealias Sym = Int32

public enum Symbols {
    private static var names: ContiguousArray<String> = []
    private static var canonOf: ContiguousArray<Sym> = []
    private static var table: [String: Sym] = [:]

    public static func intern(_ s: String) -> Sym {
        if let id = table[s] { return id }
        let id = Sym(names.count)
        names.append(s)
        canonOf.append(id)
        table[s] = id
        let low = s.lowercased()
        if low != s { canonOf[Int(id)] = intern(low) }
        return id
    }

    @inline(__always) public static func canon(_ s: Sym) -> Sym { canonOf[Int(s)] }
    @inline(__always) public static func name(_ s: Sym) -> String { names[Int(s)] }
    @inline(__always) public static func same(_ a: Sym, _ b: Sym) -> Bool {
        a == b || canonOf[Int(a)] == canonOf[Int(b)]
    }
    public static var count: Int { names.count }
}
