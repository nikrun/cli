<p align="left">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://nikrun.dev/brand/nikrun-lockup-dark.svg">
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

This repository contains the **`nik` CLI** (`src/nik.*.pas`) and its zero-dependency protocol units (`src/nik.protocol.rpc/`, `src/nik.protocol.rpc.mcp/`, `src/nik.protocol.rpc.lsp/`, `src/nik.protocol.rpc.dap/`). Command parsing, help and terminal output are built on **[Pascaline](https://github.com/nikrun/pascaline)**, the Nikrun terminal library family for Free Pascal, which `nik build` fetches as a package pinned in `nik.lock`.

---

## Why Nikrun?

- **Zero System Pollution:** Everything lives cleanly in user scope (`~/.nikrun`) — no administrator/root privileges, no global `PATH` conflicts, and no broken system-wide `/etc/fpc.cfg` files.
- **Instant Multi-Version & Multi-Arch SDKs:** Switch in seconds between Free Pascal `3.2.2`, `3.2.4`, `fixes_3_2`, and nightly `3.3.1` natively across Windows, Linux, and macOS (`x86_64` & `aarch64`) without compiling the compiler yourself.
- **Declarative Projects & Packages (`nik.yaml`):** One clean manifest replaces brittle build scripts, flag chains, and opaque XML project files — complete with profiles, OS/CPU overlays, cross-compiling (`--target`), and SHA-256 lockfile-pinned packages (`nik.lock`).
- **One Binary, Zero Bloat:** SDK management (`nik sdk`), scaffolding (`nik init`), package resolution (`nik pkg`), hermetic direct-`ppc*` compilation (`nik build`), and the built-in Language Server (`nik lsp`) ship inside one native Object Pascal binary.
- **Built for CI/CD & AI Agents:** Deterministic `--json` output, live `--json-stream` NDJSON progress, read-only `nik inspect` code/schema queries, isolated worktree-safe build caches (`.nik/cache/`), and automatic TTY/`NO_COLOR`/`CI` detection make automation effortless.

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

    subgraph SDKS["Portable Free Pascal SDK Components (~/.nikrun/sdk)"]
        FPC["ppc* Compiler + Platform Binutils"]
        PPU["Precompiled Units (.ppu) & Cross Target Units"]
        SRC["Clean RTL & Packages Sources + Cross-Tools & Sysroots"]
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
# Discover & manage Free Pascal SDK components (published by nikrun/sdk)
nik sdk list                     # List locally installed SDK components (Compilers, Target Units, Cross-Tools, Sysroots)
nik sdk list --remote            # Browse available prebuilt SDK components across versions & architectures
nik sdk install 3.2.4            # Download, SHA-256 verify, and configure Free Pascal Compiler 3.2.4
nik sdk install 3.3.1            # Install Free Pascal Compiler 3.3.1 alongside 3.2.4
nik sdk install 3.3.1 --target x86_64-linux  # Install Compiler + Linux cross-compile components (Target Units, Cross-Tools, Sysroot)
nik sdk update                   # Update installed Compilers to the newest prebuilt commits (--json-stream supported)
nik sdk info 3.3.1               # Inspect Compiler health and verified toolchain paths (--json supported)
nik sdk uninstall 3.3.1          # Remove the installed Compiler that 3.3.1 resolves to

# Manage the nik CLI installation itself (unified across WinGet, install.ps1/install.sh & manual archives)
nik self install                 # Install this nik binary into ~/.nikrun/bin and register user PATH / Installed Apps
nik self update --check          # Check whether a newer nik CLI release is available (--json supported)
nik self update                  # Download, SHA-256 verify, and update nik in place (--channel insider supported)
nik self uninstall               # Uninstall nik from ~/.nikrun/bin and clean up PATH (--purge removes SDKs & caches)

# Scaffold and build Object Pascal projects
nik init my-app                  # Scaffold a program project (applies ~/.nikrun/template.yaml if present)
nik init my-lib --lib            # Scaffold a shared library (.dll / .so / .dylib)
nik init my-units --pkg          # Scaffold a source-first Object Pascal package
nik build                        # Compile using nik.yaml (auto-installs missing SDK & hydrates dependencies)
nik build -p release             # Optimized release build (--profile release)
nik build --target x86_64-linux  # Cross-compile for another CPU/OS using managed Target Units, Cross-Tools & Sysroot
nik build --locked --offline     # Hermetic CI/offline build using only local SDKs, nik.lock & cached packages
nik build --clean --json         # Clean checkout cache and emit structured JSON diagnostics
nik run -- --port 8080           # Build and start the program, passing arguments after --
nik test                         # Compile and run the fpcunit test units (*.test.pas) with a leak check
nik test --coverage              # Run tests with statement, branch & procedure code coverage (--coverage-lcov supported)
nik clean --stale                # Prune orphaned SDK caches and unused build cache slots
nik inspect manifest --json -p release   # Resolved nik.yaml facts (profiles, FPC, target, entry, SDK) without compiling or installing
nik inspect manifest --recursive --json  # Discover & inspect all nik.yaml manifests under a directory
nik help manifest build                  # Show built-in nik.yaml reference for a section (--json supported)
nik export manifest-schema               # Export the Draft-07 JSON Schema for nik.yaml
nik export completion bash               # Export shell tab-completion script (bash, zsh, fish, powershell)

# Inspect, fetch & update decentralized URL/path dependencies (declared in nik.yaml)
nik pkg info https://github.com/nikrun/cli  # Inspect SemVer tags & HEAD commit of any Git URL
nik pkg fetch                    # Pre-fetch all nik.yaml dependencies into ~/.nikrun/cache/pkg/ & sync nik.lock (--json-stream supported)
nik pkg update                   # Upgrade locked SemVer versions in nik.lock within nik.yaml constraints (--json-stream supported)
nik pkg list --test --offline --json        # Inspect resolved direct, transitive & test dependencies and cache status
```

### Declarative Project Manifest (`nik.yaml`)

```yaml
# yaml-language-server: $schema=https://nikrun.dev/schemas/nik-v1.schema.json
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
├── .github/            # CI build matrix, release workflow & the shared build action
├── brand/              # Nikrun brand & icon assets (Git submodule)
├── build-lib/          # Shared Nikrun build & release library (Git submodule)
├── scripts/            # Helper scripts for tasks nik does not cover
├── src/
│   ├── nik.*.pas       # The nik CLI: commands, manifest, package management, build, test runner, LSP & DAP
│   ├── *.test.pas      # fpcunit tests next to the units they test (run by `nik test`)
│   ├── nik.sdk/        # SDK components (Compiler, Target Units, Cross-Tools, Sysroot), store, remote index & resolver
│   ├── nik.protocol.rpc/     # JSON-RPC 2.0 transport shared by the MCP, LSP and DAP servers
│   ├── nik.protocol.rpc.mcp/ # Model Context Protocol types & server base
│   ├── nik.protocol.rpc.lsp/ # Language Server Protocol types & server base
│   ├── nik.protocol.rpc.dap/ # Debug Adapter Protocol types & server base
│   ├── runner/         # Reporter & coverage runtime units linked into `nik test` runners
│   └── shims/          # Headless stubs for Lazarus units pulled in by CodeTools & fpdebug
├── nik.yaml, nik.lock  # Manifest & lock file of the nik CLI itself (pins Pascaline & Lazarus)
├── version.txt         # The version of nik
├── build.ps1           # Build, test & package pipeline
└── test.ps1            # End-to-end test suite
```

---

## Development & Testing

```powershell
# 1. Initialize submodules (first-time setup). A released `nik` must be installed (https://nikrun.dev);
#    it installs the Free Pascal SDK pinned in nik.yaml into ~/.nikrun on demand.
git submodule update --init --recursive

# 2. Full build, test & package pipeline (outputs ZIP, release-notes.md & manifest.json to .out/)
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
