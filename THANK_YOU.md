# Thank you

AgentProlog is built on the shoulders of the projects below. This file credits
them, and their licenses where we were able to verify them upstream. It is
intentionally short: when in doubt, the upstream repository remains the source
of truth for its own terms.

## Direct dependencies

| Project | How referenced | License |
|---|---|---|
| `prolog-rlm` (`lost-rob0t/prolog-rlm`) | flake input, pinned at `c54fcfd2bebf1dca9a1eb95fc3afad25feed8f57` in `flake.nix`; installed into SWI-Prolog's standard `extra-pack` directory; the runtime this product is built on | MIT — Copyright (c) 2026 lost-rob0t (`LICENSE` added upstream; see prolog-rlm PR #608) |
| `deepseek-harness` (`deepseek-ai/deepseek-harness`) | External host surface (DeepSeek Harness / Cordis); developer preview, consumed as an out-of-tree plugin | MIT — Copyright (c) 2026 DeepSeek |
| `numtide/flake-utils` | flake input | MIT License (repo `LICENSE`) |
| `NixOS/nixpkgs` | flake input (`nixos-unstable`) | MIT (for the nixpkgs repository files; packages built from nixpkgs are separately licensed by their own upstreams) |

## Transitive dependencies (via `prolog-rlm`)

| Project | License | Notes |
|---|---|---|
| `mattpocock/skills` | MIT — Copyright (c) 2026 Matt Pocock | Optional pinned stable skill set vendored by `prolog-rlm` at `9c9f36ccd3995266cd675468af71639c8dde1ec5` (provenance in upstream `third_party/mattpocock-skills/UPSTREAM.md`). **Thanks to Matt Pocock.** |
| SWI-Prolog | 2-clause BSD (via nixpkgs) | Provides the `prolog-rlm` runtime and the installed pack |
| SBCL | BSD-2-Clause AND MIT | Used by `prolog-rlm` for the Common-Lisp adapter check |
| `tree-sitter` + `tree-sitter-grammars` | MIT (via nixpkgs; per-grammar terms apply; grammars shipped: c, lua, query, python, javascript, markdown, json, org, common-lisp, nim) | Project-syntax and tree-sitter-ffi toolchain in `prolog-rlm` |
| `alaviss/tree-sitter-nim` | MPL-2.0 | Pinned at `ac72ba30d16edf0be021588a9301ede4accd6cf4` by `prolog-rlm` for the Nim grammar |

## Models used

The following models have been used on this project and are named here in
credit:

- OpenAI — GPT-5.6 Luna, Terra and Sol; GPT 6 Sol, Luna and Astra; GPT 6.1 Sol and Luna
- GLM — 5.2, 5.3 and 5.3 Flash
- DeepSeek 1214
- Inkling 2 Mini

## Notes

- This repository (AgentProlog) is MIT — see the root `LICENSE` file. The
  attributions above are therefore third-party only.
- Where an upstream repository ships no license, the terms are deliberately
  **not** invented: the table above says so instead. If you maintain one of the
  projects listed here and would like a stronger credit line, open an issue in
  the relevant repository.
