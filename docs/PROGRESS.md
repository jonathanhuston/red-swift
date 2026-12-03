# Progress ledger

Plan: `docs/design.md`. One line per finished step; rulings record where the build departs from the plan and why.

## M0 — lexer, values, mold, AppKit spike

- Scaffold: SwiftPM package, three targets, MainActor default isolation, Swift Testing.
- Value model (`Value.swift`, `Context.swift`, `Objects.swift`, `Symbols.swift`), lexer (`Lexer.swift`), mold/form (`Mold.swift`).
- AppKit spike (`red --spike`, `Sources/RedView/EventLoop.swift`, `Spike.swift`): lazy NSApplication from a plain CLI process, a no-wait pass, a timer firing inside the blocking loop, a line handed over from another thread, and loop exit on window close. Output checked: `no-wait pass: idle`, `from reader thread: line("print 1 + 2")`, `loop exited, window visible: false, ticks > 3: true`. Not yet checked by eye that the window is drawn (first screenshot check is M4).
- Tests: `swift test` → 10 passed (8 lexer tests, corpus round trip over 170 upstream files and both games, mailbox test).
- M0 complete.

### Rulings

- Ruling: `lexer-test.red` at 80% is moved from M0 to M1 — the file is a quick-test script, so it needs the evaluator to run — cost if wrong: none, the M0 corpus round trip covers the lexer meanwhile.
- Ruling: the lexer is a hand-written scanner following `docs/lexer/lexer-states.txt`, not a port of the state table — easier to read and debug — cost if wrong: edge-case token differences, caught by `lexer-test.red` in M1.
- Ruling: where the lexer doc and upstream tests disagree (`-<-` and `=<=` are words; Unicode blanks delimit), the tests win.
- Ruling: `float-test.red` and `lexer-test.red` are exempt from the round-trip equality check — both contain the largest double, which Red itself molds with 16 digits and so cannot read back.
- Ruling: core types are `public` (not `package`) so RedView and the CLI can use them — cost if wrong: none for a private tool.

## M1 — evaluator, natives, errors, REPL v0

- Vendoring: `scripts/sync-red.sh` copies the 24 files in `scripts/manifest.txt` into `Vendor/red` (pinned at `f4e9d17f1`) and `scripts/embed.py` embeds them in `Sources/RedCore/Generated/VendoredSources.swift`. `RED_BOOT_DIR` reads them from disk instead.
- Evaluator (`Interpreter.swift`, `Call.swift`, `PathEval.swift`, `Runtime.swift`): shared value stack with per-call frames, `(context, index)` word bindings, left-to-right infix, refinements in path order, typed-throw `Signal` control flow, objects with prototype cloning and `on-change*`/`on-deep-change*` plumbing.
- Natives and actions: specs come from upstream `natives.red` and `actions.red`; Swift attaches implementations by name and checks the frame layout it assumes (`red --specs`, `docs/native-specs.txt`). Control flow, series, maths, comparison, `make`/`to`, reflection, sets, basic file I/O.
- Environment: `scalars.red`, `colors.red` and `functions.red` load through the directive preprocessor with **0 boot problems** (`red --boot-report`).
- Errors: catalog and templates read from upstream `system.red`; console format `*** Script Error: ... / *** Where: / *** Near :`.
- CLI: `red file.red [args]`, `red -e "code"`, bare `red` is a line-based REPL with bracket continuation.
- Conformance: `red --conform [--notes] file...` (and `scripts/conform-m1.sh`) runs upstream quick-test files expression by expression. M1 list: 22 files, 5,900+ assertions, 94% overall; per-file floors in `Tests/conformance/baseline.txt`, enforced by `swift test`.
- Headless tictactoe: the game's AI (lines 8-152) loads and plays correctly (`ticTacToeAIPlaysSensibly`).
- Tests: `swift test` → 21 passed.
- M1 complete.

### Rulings

- Ruling: `evaluation-test.red` stays at 75% for now — its failing groups are `do/trace`, `trace` and `system/...`, which the plan places in M9 and M2 — cost if wrong: none; upstream itself skips this file in interpreted mode.
- Ruling: `try-test.red` is at 87.7%, under the 90% target — five edge cases of `try/all` around `break`/`continue` with values — cost if wrong: a script relying on `try/all` to swallow a stray `break` sees an error instead; revisit in M9.
- Ruling: the conformance pass rate is passed / (passed + failed + skipped), where skipped counts assertions an error prevented from running — the lexical count of `--assert` words over-counts assertions that are meant never to run (after a `throw`).
- Ruling: every native closure carries an explicit `throws(Signal)` signature, and natives containing `do`/`catch` are functions — Swift 6.4 only infers typed throws for closures with that annotation.
- Ruling: `break`, `continue`, `return`, `exit` and `throw` raise their error at the call site when no loop, function or `catch` is active (tracked by depth counters), as upstream does, so plain `try` can catch them.
- Ruling: `random` uses a SplitMix64 generator, not upstream's Mersenne Twister — `random/seed` is repeatable here but does not reproduce real Red's sequences.
- Ruling: maps and `hash!` use linear search for now (indexing arrives in M8, as planned for `hash!`).
- Ruling: float division by zero raises `zero-divide` like integer division — float-test passes at 96% with it; cost if wrong: scripts expecting `1.#INF` from `1.0 / 0.0`.
