# AI Agent Guidelines (`nikrun/cli`)

**Nikrun** is a zero-config, user-scope toolchain for **Free Pascal & Object Pascal**. This repository (`nikrun/cli`) contains the standalone `nik` CLI (`src/nik.*.pas`) and the standalone `nikrun-lsp-protocol` (`lsp-protocol/`). The other repositories (`sdk`, `vscode`, `github-setup-nik`, `web`, `brand`, `build-lib`) are listed at https://github.com/nikrun.

---

## Essential Context & Documentation

Before designing new CLI subcommands, flags, manifests, documentation, or architectural changes, consult:

1. **[`README.md`](./README.md)** — Ecosystem architecture, `src/nik.*.pas` unit responsibilities, `nik.yaml` overview, and supported environment variables.
2. **[`lsp-protocol/README.md`](./lsp-protocol/README.md)** — Zero-dependency LSP 3.17 & JSON-RPC 2.0 library (`lsp-protocol/src/nikrun.lsp.*.pas`).
3. *(Local multi-repo workspace)* **`../internal-notes/messaging.md`**, **`../internal-notes/design-radar.md`**, & **`../internal-notes/specs/nik-yaml.md`** when present alongside this checkout.

---

## Core Engineering Rules

- **Terminology:** Follow the binding rules in `../AGENTS.md` and `../internal-notes/messaging.md` when present locally. In short: **Nikrun** (prose, no backticks) = the ecosystem, `nik` (lowercase, backticks) = the CLI binary; keep technical identifiers (`~/.nikrun`, `NIKRUN_HOME`, `nik.yaml`, `nikrun.vscode`) in exact lowercase.
- **Pure Object Pascal & Compiler Compatibility:** Write clean `{$mode objfpc}{$H+}` code in `src/` and `lsp-protocol/src/` that compiles cleanly on **both** Free Pascal `3.2.2` and `3.3.1` with zero external runtime library dependencies (`libssl`, `libc` wrappers, etc. must not be required at runtime unless standard on the target OS). Keep `lsp-protocol/src/` strictly free of `nik.*` CLI unit imports.
- **Defensive `case` Statements:** Never write `case ... of` statements without an `else` branch. Always include an explicit `else` branch (raising an exception such as `ENikError` when an unexpected enum/value is encountered).
- **Cross-Platform Parity:** Support `win64`, `linux`, and `darwin` (`x86_64` and `aarch64`). Isolate OS-specific APIs cleanly behind `{$IFDEF WINDOWS}` / `{$IFDEF UNIX}` boundaries.
- **Agent & CI Friendly CLI:**
  - Provide `--json` output on commands that inspect state, build projects, or run tests.
  - Respect `NO_COLOR` / `--no-color`, non-TTY streams (`IsInteractiveOutput`), and `CI` environments—never block automated runs on interactive prompts.
  - Keep global state inside `~/.nikrun` (`--nikrun-home` / `NIKRUN_HOME`) and project build caches strictly checkout-local (safe for parallel Git worktrees and concurrent agents).

---

## Build & Verification Commands

Run commands from the repository root (`pwsh` / Windows PowerShell). The CLI is compiled with `nik` only (`nik build`, also inside `build.ps1`), so a released `nik` that understands the `windows` section of `nik.yaml` must be installed first (found via `-NikPath`, `PATH` or `~/.nikrun/bin`); `nik` installs the Free Pascal SDK pinned in `nik.yaml` itself. The icon and file properties of `nik.exe` come from the `windows` section, the version from the generated unit `nikmanifest` (`NIK_VERSION` in `nik.types`): a plain `nik build` uses `version` from `nik.yaml`, `build.ps1` passes the release tag with `--build-version`.

```powershell
# Full build, test & package pipeline (outputs ZIP, release-notes.json & manifest.json to .nik/bin/)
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
.\.nik\bin\nik test nik.pkg.semver.test

# Run the automated CLI & LSP end-to-end test suite directly
.\test.ps1

# CI flow (after nikrun/github-setup-nik installed the bootstrap nik): build, test & package release artifacts
.\build.ps1 -OutDir artifacts -Version "v0.1.0-build.1-channel.insider" -Profile release -Clean -RunTests
```
