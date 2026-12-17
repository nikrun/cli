# AI Agent Guidelines (`nikrun/cli`)

**Nikrun** is a zero-config, user-scope toolchain for **Free Pascal & Object Pascal**. This repository (`nikrun/cli`) contains the `nik` CLI (`src/nik.*.pas`) alongside its layered protocol units (`src/nik.protocol.rpc/`, `src/nik.protocol.rpc.mcp/`, `src/nik.protocol.rpc.lsp/`, `src/nik.protocol.rpc.dap/`). The other repositories (`sdk`, `vscode`, `github-setup`, `web`, `brand`, `build-lib`) are listed at https://github.com/nikrun.

---

## Essential Context & Documentation

Before designing new CLI subcommands, flags, manifests, documentation, or architectural changes, consult:

1. **[`README.md`](./README.md)** — Ecosystem architecture, repository structure, `nik.yaml` overview, and supported environment variables.
2. *(Local multi-repo workspace)* **`../internal-notes/messaging.md`**, **`../internal-notes/design-radar.md`**, & **`../internal-notes/specs/nik-yaml.md`** when present alongside this checkout.

---

## Core Engineering Rules

- **Terminology:** Follow the binding rules in `../AGENTS.md` and `../internal-notes/messaging.md` when present locally. In short: **Nikrun** (prose, no backticks) = the ecosystem, `nik` (lowercase, backticks) = the CLI binary; keep technical identifiers (`~/.nikrun`, `NIKRUN_HOME`, `nik.yaml`, `nikrun.nikrun`) in exact lowercase.
- **Pure Object Pascal & Compiler Compatibility:** Write clean Object Pascal (`mode: objfpc`, `longStrings: true`, `modeSwitches: [advancedRecords]`) in `src/` that compiles cleanly on **both** Free Pascal `3.2.2` and `3.3.1` with zero external runtime library dependencies (`libssl`, `libc` wrappers, etc. must not be required at runtime unless standard on the target OS). These dialect switches are configured centrally in `nik.yaml`—do **not** repeat `{$mode objfpc}{$H+}` or `{$modeswitch advancedrecords}` in `src/` file headers (the sole exception is `src/runner/nikrun_test_reporter.pas`, which is embedded into user test runners with arbitrary project modes). Keep `src/nik.protocol.rpc*/` strictly free of non-protocol `nik.*` CLI unit imports.
- **Defensive `case` Statements:** Never write `case ... of` statements without an `else` branch. Always include an explicit `else` branch (raising an exception such as `ENikError` when an unexpected enum/value is encountered).
  - Free Pascal 3.3.1 reports the `else` of a `case` that lists every value of an enum as warning `6018 Unreachable code`. Keep the `else` and wrap the whole routine in `{$push}{$warn 6018 off}` … `{$pop}` (before the header and after its final `end;`). The switch only takes effect around a top-level routine or method: inside a routine, or around a nested routine, the compiler ignores it. Do not turn 6018 off for a whole unit or project.
- **Cross-Platform Parity:** Support `win64`, `linux`, and `darwin` (`x86_64` and `aarch64`). Isolate OS-specific APIs cleanly behind `{$IFDEF WINDOWS}` / `{$IFDEF UNIX}` boundaries.
- **Agent & CI Friendly CLI:**
  - Provide `--json` output on commands that inspect state, build projects, or run tests.
  - Respect `NO_COLOR` / `--no-color`, non-TTY streams (`IsInteractiveOutput`), and `CI` environments—never block automated runs on interactive prompts.
  - Keep global state inside `~/.nikrun` (`--nikrun-home` / `NIKRUN_HOME`) and project build caches strictly checkout-local (safe for parallel Git worktrees and concurrent agents).

---

## Build & Verification Commands

Run commands from the repository root (`pwsh` / Windows PowerShell). The CLI is compiled with `nik` only (`nik build`, also inside `build.ps1`), so a released `nik` that understands the `windows` section of `nik.yaml` must be installed first (found via `-NikPath`, `PATH` or `~/.nikrun/bin`); `nik` installs the Free Pascal SDK pinned in `nik.yaml` itself. The icon and file properties of `nik.exe` come from the `windows` section, the version from the generated unit `nikmanifest` (`NIK_VERSION` in `nik.version`). `version.txt` is the only source of the version (the release workflow bumps it), `nik.yaml` has no `version`: a plain `nik build` therefore reports `0.1.0`, and `test.ps1 -SkipBuild` rejects such a binary. `build.ps1` passes `version.txt` or the release tag with `--build-version`; by hand use `nik build --build-version (Get-Content version.txt)`. `build.ps1` builds and tests with `--locked`, so a stale `nik.lock` fails the build. The profile `fpc322` builds with Free Pascal 3.2.2 (CI job `fpc322`; there is no 3.2.2 SDK for `aarch64-win64`).

```powershell
# Full build, test & package pipeline (outputs ZIP, release-notes.md & manifest.json to .out/)
.\build.ps1

# Fast local compile only (skips test suites) -> .nik/bin/nik[.exe]
.\build.ps1 -Profile debug -RunTests:$false

# Build optimized release binary & install into ~/.nikrun/bin
.\build.ps1 -Profile release -Install -RunTests:$false

# Release-style build in two stages: the freshly built nik compiles the CLI a second time and that binary is tested and packaged
.\build.ps1 -TwoStage

# Run the `nik` unit tests (fpcunit `*.test.pas` units next to the code, heaptrc leak check)
.\.nik\bin\nik test
.\.nik\bin\nik test --list --json
.\.nik\bin\nik test nik.semver.test

# Build and test with the oldest supported compiler, Free Pascal 3.2.2 (x86_64 or Linux/macOS hosts)
nik build --profile fpc322 --build-version (Get-Content version.txt)
.\.nik\bin\nik test --profile fpc322

# Run the automated CLI & LSP end-to-end test suite directly
.\test.ps1

# CI flow (after nikrun/github-setup installed the bootstrap nik): build, test & package release artifacts
.\build.ps1 -OutDir artifacts -Version "v0.1.0-build.1-channel.insider" -Profile release -Clean -RunTests
```
