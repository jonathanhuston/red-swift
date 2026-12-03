# Progress ledger

Plan: `docs/design.md`. One line per finished step; rulings record where the build departs from the plan and why.

## M0 — lexer, values, mold, AppKit spike

- Scaffold: SwiftPM package, three targets, MainActor default isolation, Swift Testing.
- Value model (`Value.swift`, `Context.swift`, `Objects.swift`, `Symbols.swift`), lexer (`Lexer.swift`), mold/form (`Mold.swift`).
- Tests: `swift test` → 9 passed (8 lexer tests + corpus round trip over 170 upstream files and both games).

### Rulings

- Ruling: `lexer-test.red` at 80% is moved from M0 to M1 — the file is a quick-test script, so it needs the evaluator to run — cost if wrong: none, the M0 corpus round trip covers the lexer meanwhile.
- Ruling: the lexer is a hand-written scanner following `docs/lexer/lexer-states.txt`, not a port of the state table — easier to read and debug — cost if wrong: edge-case token differences, caught by `lexer-test.red` in M1.
- Ruling: where the lexer doc and upstream tests disagree (`-<-` and `=<=` are words; Unicode blanks delimit), the tests win.
- Ruling: `float-test.red` and `lexer-test.red` are exempt from the round-trip equality check — both contain the largest double, which Red itself molds with 16 digits and so cannot read back.
- Ruling: core types are `public` (not `package`) so RedView and the CLI can use them — cost if wrong: none for a private tool.
