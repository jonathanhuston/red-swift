import Foundation

/// What became of a top-level evaluation.
public enum Outcome {
    case value(Value)
    /// The console text of the error.
    case failed(String)
    case quit(Int32)
    case halted
}

extension Interpreter {
    /// Evaluates source text at top level, turning every non-local exit into an `Outcome`.
    public func execute(_ text: String, isScript: Bool = false) -> Outcome {
        do {
            return .value(try evaluate(text, isScript: isScript))
        } catch {
            return outcome(of: error)
        }
    }

    public func evaluate(_ text: String, isScript: Bool) throws(Signal) -> Value {
        var source = text
        var from = 0
        if isScript {
            // a script starts at its Red [...] header; anything before it is ignored
            guard let r = Interpreter.headerRange(in: text) else {
                throw error("syntax", "no-header", .str("script"))
            }
            source = String(text[r.lowerBound...])
            from = 2
        }
        let buf = try load(source)
        if isScript { try preprocessUser(buf, file: scriptFile ?? "script.red") }
        return try evalBlock(buf, from)
    }

    /// Assigns an object field as Red code would (firing `on-change*`), reporting any error.
    public func assignField(_ object: Context, _ index: Int, _ value: Value) -> Outcome {
        do {
            try setObjectField(object, index, value, word: Word(object.syms[index], ctx: object, index: Int32(index)))
            return .value(value)
        } catch {
            return outcome(of: error)
        }
    }

    /// What a top-level evaluation ended with. `resetStack` is for the top level only: a nested
    /// dispatch (a GUI event handler run while `view` is still on the stack) must leave the
    /// frames below it alone; the failed call has already unwound its own.
    public func outcome(of signal: Signal, resetStack: Bool = true) -> Outcome {
        if resetStack {
            sp = 0
            depth = 0
            loopDepth = 0
            fnDepth = 0
            catchDepth = 0
            callNames.removeAll()
        }
        var s = signal
        switch s {
        case .breakLoop, .continueLoop, .returnFn, .exitFn, .thrown: s = strayError(s)
        default: break
        }
        switch s {
        case .quit: return .quit(quitStatus)
        case .halt: return .halted
        default:
            if case .error(let e) = errorValue {
                errorValue = .none
                return .failed(formError(e))
            }
            return .failed("*** Internal Error: unknown failure")
        }
    }

    static func headerRange(in text: String) -> Range<String.Index>? {
        var search = text.startIndex..<text.endIndex
        while let r = text.range(of: "Red", options: [], range: search) {
            var i = r.upperBound
            while i < text.endIndex, text[i] == " " || text[i] == "\t" || text[i] == "\n" || text[i] == "\r" { i = text.index(after: i) }
            let before = r.lowerBound == text.startIndex ? " " : text[text.index(before: r.lowerBound)]
            // a byte-order mark may sit right before the header
            if i < text.endIndex, text[i] == "[",
                before == " " || before == "\n" || before == "\t" || before == "\r" || before == "\u{FEFF}" || before == "\r\n"
            {
                return r.lowerBound..<i
            }
            search = r.upperBound..<text.endIndex
        }
        return nil
    }

    /// The `== value` line the console prints for a result, or nil for unset.
    /// Long values are cut to the console width and end in "...", as upstream's console does.
    public func resultLine(_ v: Value, width: Int = 80) -> String? {
        if case .unset = v { return nil }
        let limit = Swift.max(20, width - 3)
        var text = Molder.mold(v, limit: limit + 1)
        if text.unicodeScalars.count > limit - 3 {
            text = String(String.UnicodeScalarView(text.unicodeScalars.prefix(limit - 3))) + "..."
        }
        return "== " + text
    }
}

extension Interpreter {
    /// Which global words are functions and datatypes right now, for the console's colouring.
    public func wordClasses() -> WordClasses {
        var classes = WordClasses.basic
        for (i, sym) in global.syms.enumerated() where i < global.values.count {
            switch global.values[i] {
            case .function, .native, .op: classes.functions.insert(Symbols.name(sym).lowercased())
            case .datatype, .typeset: classes.datatypes.insert(Symbols.name(sym).lowercased())
            default: break
            }
        }
        return classes
    }
}
