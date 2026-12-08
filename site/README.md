# Marko microsite

A self-contained static microsite for the Marko app. No build step, no package
manager, no framework.

## Brand

The microsite has its **own** minimal identity, drawn from the Marko brand mark
(`marko-mark.png`): a warm paper ground, deep midnight ink, a periwinkle accent
(from the folded corner), generous rounding, and the `#` as a quiet motif. The
only Ample reference is a single small line in the footer.

## Files

- `index.html` — the entire site: inline CSS and inline JS (copy-to-clipboard
  buttons). No framework, no inline SVG logos.
- `marko-mark.png` — the Marko brand mark (a smiling Markdown document). It has
  a transparent background, so it sits on the dark hero tile and in the header.
- `marko-window.png` / `marko-window-dark.png` — matched 1280x633 screenshots
  of the editor in light and dark themes, copied from `../preview-light.png` and
  `../preview-dark.png`. Renamed because `.gitignore` excludes `preview-*.png`.
  `index.html` swaps between them with `<picture media="(prefers-color-scheme: dark)">`
  so the site's dark mode shows the app's dark mode.
- `og-card.png` — 1200x630 social share image for link unfurls, built from the
  brand mark. Referenced by the `og:image` / `twitter:image` tags.
- `favicon.png` (256), `favicon-32.png` (32), `apple-touch-icon.png` (180) —
  the mark on a dark squircle, generated from `marko-mark.png`.

The only remote dependency is the optional Plus Jakarta Sans web font from
Google Fonts; everything degrades cleanly to system fonts offline.

## Publishing

`site/` is **not** a GitHub Pages source on the `main` branch (Pages only
serves from `/`, `/docs`, or a `gh-pages` branch). Two options:

- **Any static host (Netlify / Cloudflare Pages / Vercel):** set the publish
  directory to this `site/` folder. No config needed.
- **GitHub Pages:** either push the contents of `site/` to a `gh-pages`
  branch, or move the files into `/docs` and set Pages → `main` → `/docs`.

## Links

All outbound links assume the repo is public at
`https://github.com/ample/marko` and that the DMG is attached to the latest
GitHub Release (currently `v1.10.3` / `Marko-1.10.3.dmg`). Update the version
strings in `index.html` when cutting a new release.

**Canonical URL.** `og:url`, `og:image`, the canonical link and the Twitter tags
use the live Netlify host `https://ample-markdown-editor.netlify.app/`. Open Graph
image URLs must be absolute, so if a custom domain is attached later, replace every
occurrence of that base URL in `index.html`. The icon and share-image paths are
relative and will still resolve.
