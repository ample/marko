<p align="center">
  <img src="site/marko-mark.png" width="150" alt="Marko — a smiling Markdown document">
</p>

# Marko

A tiny, focused macOS Markdown editor: one rendered column, in-place styled
editing, native Open/Save/Close. AppKit + WKWebView, built with `swiftc` — no
Xcode project, no Electron, no Rust.

- Cmd/Ctrl+`+` zooms document type in, Cmd/Ctrl+`-` out, Cmd/Ctrl+`0` resets; zoom persists across launches.

- The reading column widens as you zoom in, capped at 85% of the window width.

## Features

- ⌘N / File > New starts a real untitled document; ⌘S saves it, ⌘O opens an existing file.


- Multiple documents in separate windows (Cmd+N / Cmd+O); drag the empty band above the text to move a window.


- GFM pipe tables render as real tables and round-trip back to Markdown.
- Cmd/Ctrl+Z walks a snapshot history back through successive edits; Cmd+Shift+Z or Ctrl+Y redoes.
- In-place styled editing: zero layout shift, no raw `**` or `##` on screen.
- Type `---` on an empty line to expand it into a full-width, minimal horizontal rule.
- Paste a URL over highlighted text (⌘V) to turn that text into a link automatically.
- Copy the whole file as raw Markdown, or copy its path, from the toolbar or the Edit menu; ⌘C still copies rich text from a selection.
- Select text to get an inline formatting bubble (bold, italic, code, strike, link, plus a block-format menu); the upper-right pill keeps only document-level actions.
- Click a rendered link or press ⌘K to inspect its text and URL, edit the URL, unlink, copy it, or open it. A link click never navigates the editor away.
- Task lists show a checkbox instead of a bullet; clicking one persists the toggle and exports back to `- [x]`.
- Drag a table column edge to resize it. Widths are stored outside the file, so the Markdown round-trips byte-for-byte.
- The document info popover shows the filename, a `~`-shortened folder, a copy-path button, and word/character counts as stats.
- The overflow menu is gone in the app; block formatting lives in a native Format menu, so it works with a bare caret.
- Task checkboxes match Bear: rounded hollow squares with a muted border, and a hanging indent so wrapped lines align with the text.
- Type `- [ ]` (or `- [x]`) to create a checkbox as you type; Enter continues the checklist.
- Enter **always** starts a new paragraph; Shift+Enter **always** inserts one visible hard line break (↵), which saves as two trailing spaces and round-trips.
- Paste is structure-aware: copied list items stay list items, Markdown blocks become real blocks, and repeated pastes never accumulate blank lines or carriage returns.
- Type `## ` (or `# ` … `###### `) for a heading and `> ` for a quote, the same way `- ` and `1. ` make lists.
- `1.` always shows its number, and a second `1.` list below an existing one stays a separate list instead of silently renumbering.
- A bullet list typed directly below another bullet list stays a separate
  list; Marko saves the second one with `*` bullets so the break survives
  reload (Markdown has no other way to express two adjacent unordered lists).
- Two adjacent lists render flush with no blank, uneditable gap, and an
  empty list item always shows its bullet before you type anything.
- Quitting (⌘Q) or closing a window with unsaved changes prompts Save / Discard / Cancel; browser tabs get the same guard.
- File ▸ Open Recent lists your last 10 documents, with a Clear Menu item.
- Marko ▸ Settings… (⌘,) is a native macOS appearance picker: System / Light / Dark.

## Build locally

```bash
./build.sh      # universal (arm64 + x86_64) Marko.app, ad-hoc signed
./package.sh    # Marko-<VERSION>.dmg (drag to Applications)
open Marko.app
```

Renderer and input-rule checks (no build needed):

```bash
node scripts/verify-lists.mjs      # Markdown list regression tests
node scripts/verify-features.mjs   # horizontal rule + smart-paste URL checks
node scripts/verify-copy.mjs       # toolbar copy actions (routing + failure reporting)
node scripts/verify-inline.mjs     # inline toolbar + link editor (structure + URL integrity)
node scripts/verify-task-info.mjs  # task lists, checkbox persistence, document info popover
node scripts/verify-menu-layout.mjs # Format menu, overflow gating, table widths, icon grid
node scripts/verify-checkbox-ux.mjs # Bear-style checkboxes, hanging indent, - [ ] input rule
node scripts/verify-editing.mjs  # hard breaks, input rules, list restarts, paste normalization
node scripts/verify-markdown-spec.mjs  # CommonMark block invariants
python3 scripts/native-selftest.py  # quit/close guard + editing rules in the built WKWebView (local GUI session only)
```
`scripts/editing-qa.js` is a browser harness: load `index.html` in a real
browser and evaluate the file to run 36 DOM-level editing assertions.

## Markdown conformance

The `.md` file is the source of truth; the editor renders it, but must never
show a structure Markdown cannot express.

- Headings, lists, quotes, code blocks, tables and rules are **blocks**. A
  paragraph or heading may contain only inline content. WebKit's native
  editing commands (`formatBlock`, list insertion, drag/drop) can nest a
  block inside a paragraph, which would draw a heading on the same line as
  regular text. `sanitizeBlockStructure()` detects and repairs that on every
  change; `scripts/verify-markdown-spec.mjs` guards it in CI.
- Empty list items are written as `- ` / `1. ` (with the space after the
  marker), never a bare `-` line.
- `python3 scripts/native-selftest.py` runs the same block checks inside the
  real WKWebView.

**Known simplification:** a blank line followed by an indented lazy
continuation (`- item` then blank line then `  continued`) renders as one
list item on one line rather than a loose list with two paragraphs. Splitting
it produced outdented bullets (the v1.4.1 bug), so the text is preserved and
only the loose-list paragraph wrapping is normalized.

Local builds are **ad-hoc signed** — they run on this Mac but Gatekeeper will
block them on another computer. That is what CI is for.

## CI / releases

- `.github/workflows/ci.yml` — free, no secrets. Builds + verifies on every
  push and PR, uploads an ad-hoc DMG artifact.
- `.github/workflows/release.yml` — on a `v*` tag: imports a Developer ID cert
  into a throwaway keychain, signs with hardened runtime + secure timestamp,
  notarizes and staples the DMG, checks Gatekeeper, and publishes a Release
  with `Marko-<version>.dmg` attached.

See [docs/RELEASING.md](docs/RELEASING.md) for the exact secrets, how to export
them, and how to cut a release.

## Install from a release

Download `Marko-<version>.dmg` from the GitHub Release, open it, drag **Marko** into
Applications, launch. Gatekeeper accepts it because it is Developer ID signed
and notarized.

## Website

The promotional microsite lives in [`site/`](site/index.html) — a self-contained
static page with no build step. See [`site/README.md`](site/README.md) for how
to publish it.

## License

MIT © 2026 Ample. See [LICENSE](LICENSE).
