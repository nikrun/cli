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

This repository contains the standalone **`nik` CLI** (`src/nik.*.pas`) and its zero-dependency JSON-RPC protocol servers (`nik lsp`, `nik dap`, `nik mcp`) for the **Nikrun** ecosystem. Written in Object Pascal with zero external runtime dependencies, `nik` manages portable Free Pascal SDKs, `nik.yaml` builds, cross-compilation, decentralized `nik.lock` packages, `fpcunit` test execution & code coverage, and editor/agent intelligence strictly in user scope (`~/.nikrun`).

Command parsing, help rendering, and terminal output are built on **[Pascaline](https://github.com/nikrun/pascaline)**, pinned in [`nik.lock`](./nik.lock).

---

## Documentation

All end-user guides, workflows, and reference tables live on **[nikrun.dev/docs](https://nikrun.dev/docs/)**:

- **Getting Started:** [Overview & Comparison](https://nikrun.dev/docs/) · [Installation](https://nikrun.dev/docs/installation) · [Quickstart](https://nikrun.dev/docs/quickstart)
- **Core Workflow:** [SDK Management](https://nikrun.dev/docs/sdks) · [Projects (`nik.yaml`)](https://nikrun.dev/docs/projects) · [Building](https://nikrun.dev/docs/builds) · [Cross-Compiling](https://nikrun.dev/docs/cross-compiling) · [Running](https://nikrun.dev/docs/running) · [Testing & Coverage](https://nikrun.dev/docs/testing) · [Packages](https://nikrun.dev/docs/packages)
- **Editor & Automation:** [VS Code Extension](https://nikrun.dev/docs/vscode) · [CI/CD](https://nikrun.dev/docs/ci) · [AI Agents & MCP](https://nikrun.dev/docs/ai-agents)
- **Reference:** [CLI Commands](https://nikrun.dev/docs/reference/cli) · [Manifest & Lockfile](https://nikrun.dev/docs/reference/manifest) · [Paths & Environment (`NIKRUN_HOME`)](https://nikrun.dev/docs/reference/environment) · [FAQ & Licensing](https://nikrun.dev/docs/reference/faq)

---

## Repository Structure

```text
cli/
├── .github/            # CI build matrix, release workflow & the shared build action
├── brand/              # Nikrun brand & icon assets (Git submodule)
├── build-lib/          # Shared Nikrun build & release library (Git submodule)
├── scripts/            # Helper scripts for tasks nik does not cover
├── src/
│   ├── nik.*.pas       # The nik CLI: commands, manifest, package management, build, test runner, LSP, DAP & MCP
│   ├── *.test.pas      # fpcunit tests next to the units they test (run by `nik test`)
│   ├── nik.sdk/        # SDK components (Compiler, Target Units, Cross-Tools, Sysroot, Docs), store, remote index & resolver
│   ├── nik.protocol.rpc/     # JSON-RPC 2.0 transport shared by the MCP, LSP and DAP servers
│   ├── nik.protocol.rpc.mcp/ # Model Context Protocol types & server base
│   ├── nik.protocol.rpc.lsp/ # Language Server Protocol types & server base
│   ├── nik.protocol.rpc.dap/ # Debug Adapter Protocol types & server base
│   └── runner/         # Reporter & coverage runtime units linked into `nik test` runners
├── tests/e2e/          # End-to-end tests run by test.ps1
│   ├── <area>.ps1      # One area each: repo, cli, sdk, init, build, cross, test, lsp, dap, pkg, self, ...
│   ├── lib/            # Helpers shared by the areas (running nik, mock SDKs & HTTP server, LSP & DAP clients)
│   └── fixtures/       # Pascal sources of the test projects, one folder per area
├── nik.yaml, nik.lock  # Manifest & lock file of the nik CLI itself (pins Pascaline & Lazarus)
├── version.txt         # The version of nik
├── build.ps1           # Build, test & package pipeline
└── test.ps1            # Runs the end-to-end tests (all areas, or a selection with -Area)
```

---

## Development & Testing

```powershell
# 1. Initialize submodules (first-time setup). A released `nik` must be installed (https://nikrun.dev/docs/installation);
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
#     nik.yaml has no version: version.txt is the only source, so pass the local dev tag when building by hand.
nik build --profile fpc322 --build-version "v$((Get-Content version.txt).Trim())-build.0-channel.dev"
.\.nik\bin\nik test --profile fpc322

# 6. Run full end-to-end CLI, LSP, DAP & MCP test suite standalone
.\test.ps1

# Only some areas of it, with the nik built before (a failure is reproduced in seconds)
.\test.ps1 -SkipBuild -Area sdk,build
.\test.ps1 -SkipBuild -Area lsp*
```

---

## License

Copyright (c) 2026 The Nikrun Contributors.

Licensed under the **GNU General Public License v3.0 or later** (`GPL-3.0-or-later`) — see [LICENSE](./LICENSE) · [Privacy Policy](https://nikrun.dev/docs/reference/privacy).
