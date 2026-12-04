# Marko

A tiny, focused macOS Markdown editor: one rendered column, in-place styled
editing, native Open/Save/Close. AppKit + WKWebView, built with `swiftc` — no
Xcode project, no Electron, no Rust.

## Build locally

```bash
./build.sh      # universal (arm64 + x86_64) Marko.app, ad-hoc signed
./package.sh    # Marko.dmg (drag to Applications)
open Marko.app
```

Local builds are **ad-hoc signed** — they run on this Mac but Gatekeeper will
block them on another computer. That is what CI is for.

## CI / releases

- `.github/workflows/ci.yml` — free, no secrets. Builds + verifies on every
  push and PR, uploads an ad-hoc DMG artifact.
- `.github/workflows/release.yml` — on a `v*` tag: imports a Developer ID cert
  into a throwaway keychain, signs with hardened runtime + secure timestamp,
  notarizes and staples the DMG, checks Gatekeeper, and publishes a Release
  with `Marko.dmg` attached.

See [docs/RELEASING.md](docs/RELEASING.md) for the exact secrets, how to export
them, and how to cut a release.

## Install from a release

Download `Marko.dmg` from the GitHub Release, open it, drag **Marko** into
Applications, launch. Gatekeeper accepts it because it is Developer ID signed
and notarized.
