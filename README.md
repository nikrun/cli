<p align="left">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://nikrun.dev/brand/nikrun-lockup-dark-mono.svg">
    <img alt="Nikrun" src="https://nikrun.dev/brand/nikrun-lockup-light.svg" height="52">
  </picture>
</p>

# Nikrun CLI

[![Build and Test](https://github.com/nikrun/cli/actions/workflows/build.yml/badge.svg)](https://github.com/nikrun/cli/actions/workflows/build.yml)
[![Build Portable Free Pascal SDKs](https://github.com/nikrun/sdk/actions/workflows/build-fpc-sdk.yml/badge.svg)](https://github.com/nikrun/sdk/actions/workflows/build-fpc-sdk.yml)
[![License: GPL-3.0-or-later](https://img.shields.io/badge/license-GPL--3.0--or--later-blue.svg)](./LICENSE)
[![Website: nikrun.dev](https://img.shields.io/badge/website-nikrun.dev-0b0e14)](https://nikrun.dev)

> **Zero-config toolchain, SDK manager, `nik.yaml` build system, package manager, and Language Server (`nik`) for Free Pascal.**

[nikrun.dev](https://nikrun.dev) · **[CLI](https://github.com/nikrun/cli)** · [SDKs](https://github.com/nikrun/sdk) · [VS Code Extension](https://github.com/nikrun/vscode) · [GitHub Action](https://github.com/nikrun/github-setup) · [Website](https://github.com/nikrun/web) · [Examples](https://github.com/nikrun/examples)

---

**Nikrun** *(named in tribute to [Niklaus Wirth](https://en.wikipedia.org/wiki/Niklaus_Wirth))* brings the cohesive workflow of modern ecosystems like Rust (`rustup` + `cargo`) and Go to **Free Pascal & Object Pascal**. At its core sits the standalone **`nik` CLI** — a single native binary with zero external runtime dependencies that unites portable compiler SDKs, declarative `nik.yaml` builds, decentralized `nik.lock` packages, and a built-in Language Server strictly in user scope (`~/.nikrun`).

This repository contains the **`nik` CLI** (`src/nik.*.pas`) and the standalone, zero-dependency **[`nikrun-lsp-protocol`](./lsp-protocol/README.md)** library (`lsp-protocol/`). Command parsing, help and terminal output are built on **[Pascaline](https://github.com/nikrun/pascaline)**, the Nikrun terminal library family for Free Pascal, which `nik build` fetches as a package pinned in `nik.lock`.

---

## Why Nikrun?

- **Zero System Pollution:** Everything lives cleanly in user scope (`~/.nikrun`) — no administrator/root privileges, no global `PATH` conflicts, and no broken system-wide `/etc/fpc.cfg` files.
- **Instant Multi-Version & Multi-Arch SDKs:** Switch in seconds between Free Pascal `3.2.2`, `3.2.4`, `fixes_3_2`, and nightly `3.3.1` natively across Windows, Linux, and macOS (`x86_64` & `aarch64`) without compiling the compiler yourself.
- **Declarative Projects & Packages (`nik.yaml`):** One clean manifest replaces brittle build scripts, flag chains, and opaque XML project files — complete with profiles, OS/CPU overlays, and SHA-256 lockfile-pinned packages (`nik.lock`).
- **One Binary, Zero Bloat:** SDK management (`nik sdk`), scaffolding (`nik init`), package resolution (`nik pkg`), hermetic direct-`ppc*` compilation (`nik build`), and the built-in Language Server (`nik lsp`) ship inside one native Object Pascal binary.
- **Built for CI/CD & AI Agents:** Deterministic `--json` output, isolated worktree-safe build caches (`.nik/cache/`), and automatic TTY/`NO_COLOR`/`CI` detection make automation effortless.

### How Nikrun Compares

| Aspect | Official freepascal.org Installers | fpcupdeluxe | Nikrun |
| :--- | :--- | :--- | :--- |
| **Setup & System Impact** | Global OS installers (admin/root required, global `/etc/fpc.cfg` & `PATH`) | GUI/CLI builder that compiles FPC & Lazarus locally from source | **100% user scope (`~/.nikrun`)**, zero admin rights, prebuilt portable SDKs |
| **Versions & Nightly Trunk** | Infrequent static releases; parallel installs easily collide | Supports branches/trunk, but requires long local builds & host tools | **`3.2.2`, `3.2.4`, `fixes_3_2` & nightly `3.3.1` side by side in seconds** |
| **Modern OS & ARM64** | No native Windows ARM64 download; sysroot hurdles on modern macOS | Relies on local source patches & bootstrap binaries | **Works out of the box on Win, Linux & macOS (`x86_64` & `aarch64`, incl. Win ARM64)** |
| **Project, IDE & Automation** | Compiler distribution only (sources often separate; no manifest or LSP) | Focused on toolchain building & Lazarus IDE | **End-to-end:** bundled RTL sources, `nik.yaml`, `nik pkg`, `nik build`, `nik lsp`, VS Code & `--json` |

---

## Ecosystem Architecture

```mermaid
flowchart TB
    VSC["Nikrun for VS Code (nikrun/vscode)"]
    USER["Developer / AI Agent (Terminal)"]
    MANIFEST["nik.yaml & nik.lock"]

    subgraph NIK["nik CLI (nikrun/cli)"]
        SDKM["SDK Manager (nik sdk)"]
        INIT["Project Scaffolder (nik init)"]
        PKG["Package Engine (nik pkg)"]
        BUILD["Build Engine (nik build)"]
        LSP["Language Server (nik lsp)"]
    end

    subgraph SDKS["Portable Free Pascal SDKs (~/.nikrun/sdks)"]
        FPC["ppc* Compiler + Platform Binutils"]
        PPU["Precompiled Units (.ppu)"]
        SRC["Clean RTL & Packages Sources"]
    end

    REG["nikrun/sdk Releases (index.json)"]

    USER --> NIK
    VSC <-->|"LSP (stdio)"| LSP
    VSC --> BUILD
    VSC --> SDKM

    MANIFEST --> PKG
    MANIFEST --> BUILD
    MANIFEST --> LSP

    SDKM <-->|"Download & Verify SHA-256"| REG
    SDKM --> SDKS
    BUILD -.->|"Auto-Install Missing SDK"| SDKM
    BUILD --> FPC
    BUILD --> PPU
    LSP --> SRC
```

---

## Quick Start

```bash
# Discover & manage Free Pascal SDKs (published by nikrun/sdk)
nik sdk list                     # List locally installed SDKs
nik sdk list --remote            # Browse available prebuilt SDKs across versions & architectures
nik sdk install 3.2.4            # Download, SHA-256 verify, and configure Free Pascal 3.2.4
nik sdk install 3.3.1            # Install Free Pascal 3.3.1 alongside 3.2.4
nik sdk update                   # Update installed SDKs to the newest prebuilt commits
nik sdk info 3.3.1               # Inspect SDK health and verified toolchain paths (--json supported)
nik sdk uninstall 3.3.1          # Remove the installed SDK that 3.3.1 resolves to

# Scaffold and build Object Pascal projects
nik init my-app                  # Scaffold a program project (applies ~/.nikrun/template.yaml if present)
nik init my-lib --lib            # Scaffold a shared library (.dll / .so / .dylib)
nik init my-units --pkg          # Scaffold a source-first Object Pascal package
nik build                        # Compile using nik.yaml (auto-installs missing SDK & hydrates dependencies)
nik build -p release             # Optimized release build (--profile release)
nik build --locked --offline     # Hermetic CI/offline build using only local SDKs, nik.lock & cached packages
nik build --clean --json         # Clean checkout cache and emit structured JSON diagnostics
nik run -- --port 8080           # Build and start the program, passing arguments after --
nik test                         # Compile and run the fpcunit test units (*.test.pas) with a leak check
nik manifest --json -p release   # Resolved nik.yaml facts (profiles, FPC, target, entry, SDK) without compiling or installing

# Inspect, fetch & update decentralized URL/path dependencies (declared in nik.yaml)
nik pkg info https://github.com/nikrun/cli  # Inspect SemVer tags & HEAD commit of any Git URL
nik pkg fetch                    # Pre-fetch all nik.yaml dependencies into ~/.nikrun/cache/pkg/ & sync nik.lock
nik pkg update                   # Upgrade locked SemVer versions in nik.lock within nik.yaml constraints
nik pkg list --json              # Inspect resolved direct & transitive dependency graph
```

### Declarative Project Manifest (`nik.yaml`)

```yaml
schemaVersion: 1

program:
  name: my-app
  version: 0.1.0
  entry: src/main.pas

  toolchain:
    fpc: 3.2.4              # Exact Free Pascal SDK version ("3.2.2", "3.2.4", "3.3.1")

  build:
    mode: objfpc
    longStrings: true
    cOperators: true
    modeSwitches: [advancedRecords, typeHelpers]
    unitPaths: [src]

  windows:                  # Windows only: icon, VERSIONINFO (Explorer properties) and application manifest
    icon: assets/my-app.ico
    info:
      company: Example GmbH
      copyright: "Copyright (c) 2026 Example GmbH"
    manifest:
      dpiAwareness: perMonitorV2
      utf8: true

  profiles:
    debug:
      build:
        defines: [DEBUG]
        debugInfo: dwarf3
        checks: [range, overflow, io]
    release:
      build:
        defines: ["$reset", RELEASE]
        optimization: 3
        smartLink: true
        stripSymbols: true
    trunk:
      toolchain:
        fpc: "3.3.1"
```

Every `program` and `library` build also gets a generated unit **`nikmanifest`** with `ProjectName`, `ProjectVersion`, `ProjectVersionMajor/Minor/Patch/Build`, `ProjectDescription`, `ProjectLicense`, `ProjectRepository`, `ProjectAuthors`, `BuildProfile`, `BuildTarget` and `BuildFpcVersion`. One `uses nikmanifest;` line in the program exposes them and links the `windows` resource. `nik build --build-version <tag>` replaces `version` for a build (for example a CI tag); it feeds the unit and the Windows `VERSIONINFO`.

---

## Repository Structure

```text
cli/
├── .github/
│   ├── actions/build/           # Composite GitHub Action for SDK prep, build, test & packaging
│   └── workflows/
│       ├── build.yml            # Multi-OS / Multi-Arch CI build & integration test matrix
│       └── release.yml          # Stable & Insider release workflow + auto version bump PRs
├── brand/                       # Shared Nikrun brand & icon assets (Git submodule)
├── build-lib/                   # Shared Nikrun build & release library (Git submodule)
├── lsp-protocol/                # Standalone, zero-dependency LSP 3.17 & JSON-RPC 2.0 library
│   ├── src/nikrun.lsp.*.pas
│   ├── src/nikrun.lsp.*.test.pas  # fpcunit tests next to the units (run by `nik test`)
│   └── test.ps1                 # Dependency boundary check, then `nik test`
├── src/
│   ├── nik.pas                  # CLI entry point & global argument dispatcher
│   ├── nik.version.pas          # NIK_VERSION, taken from the generated unit nikmanifest
│   ├── nik.types.pas            # Domain records, constants & ENikError exception type
│   ├── nik.log.pas              # Messages of the domain units (steps, info, warnings, progress); nik.term routes them
│   ├── nik.term.pas             # Terminal output on top of Pascaline: theme, styled messages, progress, JSON
│   ├── nik.cli.pas              # Pascaline command tree glue: global options, exit codes, JSON errors, console sink
│   ├── nik.logo.pas             # Nikrun logo as terminal art (`nik version`, `nik --version`)
│   ├── nik.platform.pas         # Host OS/CPU architecture detection & startup hardening
│   ├── nik.process.pas          # Child process start & exit codes (waitpid status -> code, signal N -> 128+N), Windows job guard
│   ├── nik.paths.pas            # ~/.nikrun directory layout & path manipulation helpers
│   ├── nik.fs.pas               # Filesystem directory operations & UTF-8 file I/O
│   ├── nik.sha256.pas           # Pure Object Pascal streaming SHA-256 (RFC 6234)
│   ├── nik.http.pas             # HTTPS/HTTP & file:// client (WinInet on Windows, curl/wget on Unix)
│   ├── nik.archive.pas          # .zip / .tar.gz / .tgz extraction & single-root unwrapping
│   ├── nik.sdk.config.pas       # sdk-manifest.json, index.json & isolated fpc.cfg generator
│   ├── nik.sdk.manager.pas      # SDK discovery, version resolution, download, verification & lifecycle
│   ├── nik.cmd.sdk.pas          # `nik sdk` command definitions & formatters
│   ├── nik.pkg.types.pas        # Canonical package IDs, URL/path disambiguation & lockfile records
│   ├── nik.pkg.spec.pas         # Syntax of `dependencies` entries (compact string & mapping form) -> TDependencySpec
│   ├── nik.pkg.semver.pas       # SemVer 2.0 parser, constraint evaluator & MVS selector
│   ├── nik.pkg.lock.pas         # Deterministic nik.lock YAML I/O & directory-tree SHA-256 hashing
│   ├── nik.pkg.fetch.pas        # Git Smart HTTP / git CLI discovery & immutable ~/.nikrun/cache/pkg/ fetcher
│   ├── nik.pkg.resolve.pas      # Transitive MVS package graph resolver & local URL override engine
│   ├── nik.cmd.pkg.pas          # `nik pkg` command definitions (`fetch`, `update`, `list`, `info`)
│   ├── nik.cmd.init.pas         # `nik init` project scaffolder & ~/.nikrun/template.yaml loader
│   ├── nik.source.pas           # SOURCE argument of `nik build` / `nik run`: project, single Pascal file or web URL
│   ├── nik.source.url.pas       # Network-free parsing of GitHub/GitLab/Codeberg repository & file URLs
│   ├── nik.yaml.pas             # Pure Object Pascal YAML subset parser with line tracking
│   ├── nik.manifest.types.pas   # nik.yaml domain records, overlay records & TResolvedManifest
│   ├── nik.manifest.io.pas      # nik.yaml discovery, YAML deserialization & strict schema validation
│   ├── nik.manifest.schema.pas  # Allowed nik.yaml keys per section (validation, LSP completion & hover)
│   ├── nik.manifest.resolve.pas # In-memory targets, test & profiles overlay resolver
│   ├── nik.gen.pas              # Writes generated project files (unit nikmanifest, Windows resource via fpcres)
│   ├── nik.gen.manifest.pas     # Source text of the generated unit nikmanifest
│   ├── nik.gen.winres.pas       # .rc script & application manifest XML for the `windows` section
│   ├── nik.compiler.diag.pas    # Free Pascal (ppc*) diagnostic parser (file, line, col, code, severity)
│   ├── nik.compiler.types.pas   # Manifest-agnostic compiler contract (TCompileSpec & TCompileResult)
│   ├── nik.compiler.pas         # Hermetic ppc* flag builder & compiler process runner
│   ├── nik.project.pas          # Project target bridge (nik.manifest.* + nik.sdk.* -> TCompileSpec)
│   ├── nik.build.pipeline.pas   # Shared by `nik build` / `nik run`: build flags, SOURCE, the build & its human/JSON output
│   ├── nik.cmd.build.pas        # `nik build` command definition
│   ├── nik.cmd.run.pas          # `nik run`: builds like `nik build`, then starts the program
│   ├── nik.test.discovery.pas   # `nik test`: static discovery of test units, test classes & methods
│   ├── nik.test.runner.pas      # `nik test`: generated fpcunit runner program
│   ├── nik.test.protocol.pas    # `nik test`: runner event protocol, heaptrc leak report & test process
│   ├── nik.test.reporter.inc    # Generated copy of src/runner/nikrun_test_reporter.pas (scripts/embed-test-reporter.ps1)
│   ├── nik.cmd.tests.pas        # `nik test` command definition & human/JSON output
│   ├── nik.cmd.manifest.pas     # `nik manifest`: resolved nik.yaml facts for editors (no compile, no SDK install)
│   ├── nik.lsp.index.pas        # Lazarus CodeTools-backed Object Pascal AST, symbol & doc indexer
│   ├── nik.lsp.check.pas        # Non-blocking ppc* -Cn checks of open files (unsaved overlay) & of the project on save
│   ├── nik.lsp.manifest.pas     # Built-in nik.yaml LSP intelligence (Hover, SDK/path/key Completion, Outline & Go-to-Def)
│   ├── nik.lsp.server.pas       # TNikPascalLspServer binding nikrun.lsp.server to Nikrun SDKs
│   ├── nik.cmd.lsp.pas          # `nik lsp` command definition (--stdio, --socket, --profile, --log-file, --no-project-check)
│   ├── nik.testkit.pas          # Helpers shared by the unit tests (not part of nik)
│   ├── *.test.pas               # fpcunit tests next to the units they test (run by `nik test`)
│   └── runner/
│       └── nikrun_test_reporter.pas  # Reporter unit linked into every `nik test` runner
├── vendor/
│   └── lazarus/                 # Shallow Lazarus submodule providing CodeTools & LazUtils
├── version.txt                  # Single source of truth SemVer (e.g. 0.1.0)
├── changelog.yml                # Structured Keep-a-Changelog release history
├── build.ps1                    # Compiles (with a released nik), tests & packages nik-<versionTag>-<triplet>.zip + manifest.json
├── nik.yaml                     # Manifest of the `nik` CLI itself (`nik build`, `nik test`, `nik lsp` in VS Code)
├── nik.lock                     # Locked package dependencies (Pascaline) and the pinned Free Pascal SDK build
└── test.ps1                     # End-to-end integration test suite
```

---

## Development & Testing

```powershell
# 1. Initialize submodules (first-time setup). A released `nik` must be installed (https://nikrun.dev);
#    it installs the Free Pascal SDK pinned in nik.yaml into ~/.nikrun on demand.
git submodule update --init --recursive --depth 1

# 2. Full build, test & package pipeline (outputs ZIP, release-notes.json & manifest.json to .nik/bin/)
.\build.ps1

# 3. Fast local compile without running test suites -> .nik/bin/nik(.exe)
.\build.ps1 -Profile debug -RunTests:$false

# 4. Build optimized release binary and install into ~/.nikrun/bin
.\build.ps1 -Profile release -Install -RunTests:$false

# 4b. Release-style build in two stages: the freshly built nik compiles the CLI a second time (used by the release workflow)
.\build.ps1 -TwoStage

# 5. Run the `nik` unit tests (fpcunit `*.test.pas` units next to the code, with heaptrc leak check)
.\.nik\bin\nik test

# 5b. Build and test with the oldest supported compiler, Free Pascal 3.2.2 (profile fpc322; x86_64 or Linux/macOS hosts).
#     nik.yaml has no version: version.txt is the only source, so pass it when building by hand.
nik build --profile fpc322 --build-version (Get-Content version.txt)
.\.nik\bin\nik test --profile fpc322

# 6. Run full end-to-end CLI & LSP test suite standalone
.\test.ps1
```

### Environment Variables

| Variable | Description |
| :--- | :--- |
| `NIKRUN_HOME` | Overrides the default `~/.nikrun` root directory (can also be passed via `--nikrun-home <dir>` or `--nikrun-home=<dir>`). |
| `NIKRUN_SDK_INDEX_URL` | Overrides the remote `index.json` URL or local file path (can also be passed via `--index-url <url>`). |
| `NO_COLOR` | Disables ANSI colors when set to a non-empty value (can also be passed via `--no-color`). |

---

## License

Copyright (c) 2026 The Nikrun Contributors.

Licensed under the **GNU General Public License v3.0 or later** (`GPL-3.0-or-later`) — see [LICENSE](./LICENSE).

> **Note on Projects Built with Nikrun:** Using `nik` or **Nikrun for VS Code** to initialize (`nik init`), analyze (`nik lsp`), or compile (`nik build`) your own Free Pascal & Object Pascal applications, libraries, or packages imposes **no** licensing restrictions on your source code or compiled binaries. You remain free to license and distribute your own projects under any open-source or commercial/proprietary terms.
