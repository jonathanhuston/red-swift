# Notices

red-swift is Copyright (c) 2026 Jonathan Huston and is distributed under the
Boost Software License, Version 1.0 (see [LICENSE](LICENSE)).

It is an unofficial project. It is not affiliated with, sponsored by or endorsed
by the Red Foundation or the Red programming language team.

## Material derived from Red

This project is a derivative work of the Red programming language,
<https://github.com/red/red>, Copyright (c) 2011-2026 Red Foundation.

- **Copied source.** `Vendor/red/` holds unmodified copies of files from the Red
  repository at commit `f4e9d17f1`, in their original relative paths and with
  their original copyright headers. `Sources/RedCore/Generated/VendoredSources.swift`
  embeds the same files so the interpreter can load them at start-up.
  The list is in `scripts/manifest.txt`.
  - Everything under `Vendor/red/environment/` and `Vendor/red/modules/` is from
    Red's runtime and is under the Boost Software License, Version 1.0
    (`Vendor/red/BSL-License.txt`).
  - `Vendor/red/utils/preprocessor.r` is from Red's toolchain and is under the
    BSD 3-Clause License (`Vendor/red/BSD-3-License.txt`).
- **Ported source.** Parts of the Swift code under `Sources/` follow Red's runtime
  closely enough to count as translations of it, among them the evaluator, the
  `parse` engine, the sort algorithm, the datatype semantics, the Draw dialect
  parser and the macOS View backend. The Red files they follow are under the
  Boost Software License, Version 1.0.

## If you redistribute

- Source: keep `LICENSE`, this file and the two licence files in `Vendor/red/`.
- Binaries: the Boost licence asks nothing of a binary-only copy. The BSD
  3-Clause licence of `preprocessor.r`, which is embedded in the `red` binary,
  asks that its copyright notice and licence text go into the documentation or
  other materials that accompany the binary; shipping `Vendor/red/BSD-3-License.txt`
  alongside does that. The names of the Red Foundation and its contributors may
  not be used to endorse or promote products derived from it.
