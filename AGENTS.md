# AI Agent Guidelines (`nikrun/cli`)

**Nikrun** is a zero-config, user-scope toolchain for **Free Pascal & Object Pascal**. This repository (`nikrun/cli`) contains the `nik` CLI (`src/nik.*.pas`, grouped by area into `src/nik.cmd/`, `src/nik.compiler/`, `src/nik.dap/`, `src/nik.gen/`, `src/nik.lsp/`, `src/nik.manifest/`, `src/nik.pkg/`, `src/nik.test/` and further `src/nik.<area>/` folders; unit names stay flat `nik.<area>.<part>`) alongside its layered protocol units (`src/nik.protocol.rpc/`, `src/nik.protocol.rpc.mcp/`, `src/nik.protocol.rpc.lsp/`, `src/nik.protocol.rpc.dap/`). The other repositories (`sdk`, `vscode`, `github-setup`, `web`, `brand`, `build-lib`) are listed at https://github.com/nikrun.

---

## Essential Context & Documentation

Before designing new CLI subcommands, flags, manifests, documentation, or architectural changes, consult:

1. **[`README.md`](./README.md)** — Repository structure and local build/test commands for working on `nik`.
2. **[Public Documentation (`https://nikrun.dev/docs/`)](https://nikrun.dev/docs/)** ([`nikrun/web` `src/docs/`](https://github.com/nikrun/web/tree/main/src/docs)) — Canonical end-user CLI, `nik.yaml`, `nik.lock`, and environment documentation. Keep `README.md` focused on repository contributor info and link to `https://nikrun.dev/docs/...` instead of duplicating user guides.

---

## Core Engineering Rules

- **Terminology:** **Nikrun** (capitalized prose, no backticks) = the ecosystem; **`nik`** (lowercase, backticks) = the CLI binary; **Free Pascal** (always with a space). Keep technical identifiers (`~/.nikrun`, `NIKRUN_HOME`, `nik.yaml`, `nik.lock`, `nikrun.nikrun`, `nikrun.dev`) in exact lowercase.
- **Pure Object Pascal & Compiler Compatibility:** Write clean Object Pascal (`mode: objfpc`, `longStrings: true`, `modeSwitches: [advancedRecords]`) in `src/` that compiles cleanly on **both** Free Pascal `3.2.2` and `3.3.1` with zero external runtime library dependencies (`libssl`, `libc` wrappers, etc. must not be required at runtime unless standard on the target OS). These dialect switches are configured centrally in `nik.yaml`—do **not** repeat `{$mode objfpc}{$H+}` or `{$modeswitch advancedrecords}` in `src/` file headers (the sole exception is `src/runner/nikrun_test_reporter.pas`, which is embedded into user test runners with arbitrary project modes). Keep `src/nik.protocol.rpc*/` strictly free of non-protocol `nik.*` CLI unit imports.
- **Layers:** A unit lies in the folder of its area (`src/nik.<area>/`). Only basic units that know nothing of SDKs, projects or packages (`nik.types`, `nik.fs`, `nik.paths`, ...) lie directly in `src/`, and they use only each other and `nik.process`. Units and areas do not use each other in a circle, and only commands use the terminal; `scripts/check-layers.ps1` checks this (also run by `test.ps1`), exceptions are listed there with their reason.
- **Defensive `case` Statements:** Never write `case ... of` statements without an `else` branch. Always include an explicit `else` branch (raising an exception such as `ENikError` when an unexpected enum/value is encountered).
  - Free Pascal 3.3.1 reports the `else` of a `case` that lists every value of an enum as warning `6018 Unreachable code`. Keep the `else` and wrap the whole routine in `{$push}{$warn 6018 off}` … `{$pop}` (before the header and after its final `end;`). The switch only takes effect around a top-level routine or method: inside a routine, or around a nested routine, the compiler ignores it. Do not turn 6018 off for a whole unit or project.
- **Cross-Platform Parity:** Support `win64`, `linux`, and `darwin` (`x86_64` and `aarch64`). Isolate OS-specific APIs cleanly behind `{$IFDEF WINDOWS}` / `{$IFDEF UNIX}` boundaries.
- **Agent & CI Friendly CLI:**
  - Provide `--json` output on commands that inspect state, build projects, or run tests.
  - Respect `NO_COLOR` / `--no-color`, non-TTY streams (`IsInteractiveOutput`), and `CI` environments—never block automated runs on interactive prompts.
  - Keep global state inside `~/.nikrun` (`--nikrun-home` / `NIKRUN_HOME`) and project build caches strictly checkout-local (safe for parallel Git worktrees and concurrent agents).

---

## Build & Verification Commands

Run commands from the repository root (`pwsh` / Windows PowerShell). The CLI is compiled with `nik` only (`nik build`, also inside `build.ps1`), so a released `nik` that understands the `windows` section of `nik.yaml` must be installed first (found via `-NikPath`, `PATH` or `~/.nikrun/bin`); `nik` installs the Free Pascal SDK pinned in `nik.yaml` itself. The icon and file properties of `nik.exe` come from the `windows` section, the version from the generated unit `nikmanifest` (`NIK_VERSION` in `nik.version`). `version.txt` is the only source of the version (the release workflow bumps it), `nik.yaml` has no `version`: a plain `nik build` therefore reports `0.1.0`, and `test.ps1 -SkipBuild` rejects such a binary. `build.ps1` passes `<version>-dev.0` (from `version.txt`) or the SemVer version (without leading `v`) of `-Version` with `--build-version`; by hand use `nik build --build-version "$((Get-Content version.txt).Trim())-dev.0"`. `build.ps1` builds and tests with `--locked`, so a stale `nik.lock` fails the build. The profile `fpc322` builds with Free Pascal 3.2.2 (CI job `fpc322`; there is no 3.2.2 SDK for `aarch64-win64`).

```powershell
# Full build, test & package pipeline (outputs ZIP, release-notes.md & manifest.json to .out/)
.\build.ps1

# Fast local compile only (skips test suites) -> .nik/bin/nik[.exe]
.\build.ps1 -Profile debug -RunTests:$false

# Run the `nik` unit tests and end-to-end suite (see README.md for -Install, -TwoStage, and fpc322 commands)
.\.nik\bin\nik test
.\test.ps1

# Only some areas of the end-to-end suite, with the binary built before
.\test.ps1 -SkipBuild -Area sdk,lsp*
```

The end-to-end checks live in `tests/e2e/<area>.ps1`; `test.ps1` lists the areas and runs them in that order. A new check goes into the area of its command. An area sets up what it needs (`New-TestHome`, `Get-RealSdk`, `Get-CompilerHome`, mock SDKs from `$IndexUrl`), uses no variable of another area and must pass alone with `-Area`. Pascal samples of about 12 lines or more are files in `tests/e2e/fixtures/<area>/` (`Copy-Fixture`).
