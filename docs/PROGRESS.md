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

## M2 — parse, objects, environment

- `parse` dialect (`Parse.swift`): block, string and binary input; `some any opt while to thru skip end not ahead set copy collect keep into quote if remove insert change case break reject fail none`, counts and ranges, datatype/typeset/bitset matching. Upstream `parse-test.red`: 92.5%.
- Environment: `system.red` (four text patches in `VendorPatches.swift`, each anchored and checked), `reactivity.red`, `networking.red` and `console/help.red` now load; `red --boot-report` → 0 problems. `help append`, `source rejoin`, `collect`, `split`, `replace` and `react` work on upstream's own code.
- Bitsets follow upstream's representation (stored membership bits plus a "tail is ones" flag); maps keep keys whose value is `none`.
- Headless Othello (`othelloPlaysAFullGameHeadlessly`): definitions above `; ---- main ----` load, `valid-moves INIT-BOARD 1 = [20 27 38 45]`, and a computer-vs-computer game through `tick` runs to the end with all 64 squares accounted for.
- **M2 performance figure:** release build, default `THINK-TIME` of 1 s, opening position: `last-depth` = 6. (fib 27: 0.83 s; tictactoe full opening search: 0.70 s; start-up: 17 ms.)
- Conformance (M2 list): object 87.4, binding 96.0, parse 92.5, reactivity 95.6, words-of 100, map 89.5, bitset 95.4, system 80.0 (4 of 5), points 86.6, make 100, path 91.5. Baseline now covers 33 files.
- Tests: `swift test` → 22 passed. The conformance test runs the files in the `red` binary (64 MB stack) rather than in the test process.
- M2 complete.

### Rulings

- Ruling: `system-test.red` stays at 4 of 5 — the failing assertion expects `file?` to be a `routine!`, and this interpreter has no routines — cost if wrong: none for real programs.
- Ruling: boot-file directives are resolved on the loaded block, not on the text (the plan said text level for `#system`) — every vendored file lexes cleanly as Red, so block-level handling is simpler and equally safe — cost if wrong: a future upstream `#system` block that does not lex would surface as a boot problem.
- Ruling: `#do keep [...]` in the vendored files is dropped (or replaced by `none` in value position), with the generated definitions supplied natively.
