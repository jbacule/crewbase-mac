# Crewbase

A native macOS app for running AI agents through the Claude Code, Codex, Gemini and OpenCode CLIs installed on your Mac.

See [docs/PRD.md](docs/PRD.md).

## Build

Requires Xcode 16 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
xcodegen generate
xcodebuild -scheme Crewbase -destination 'platform=macOS' -derivedDataPath build build
open build/Build/Products/Debug/Crewbase.app
```

Core tests (database, parsers, run queue):

```sh
cd Packages/CrewbaseCore && swift test
```

Data lives in `~/Library/Application Support/Crewbase/crewbase.sqlite`; agent workspaces in `~/Crewbase/Agents/<slug>/`.
