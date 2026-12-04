# Marko microsite

A self-contained static microsite for the Marko app. No build step, no package
manager, no framework.

## Brand

The microsite has its **own** minimal identity, drawn from the Marko brand mark
(`marko-mark.png`): a warm paper ground, deep midnight ink, a periwinkle accent
(from the folded corner), generous rounding, and the `#` as a quiet motif. It is
deliberately unrelated to the Blood, Sweat & Tokens / Ample brutalist system.
The only Ample reference is a single small line in the footer.

## Files

- `index.html` — the entire site: inline CSS and inline JS (copy-to-clipboard
  buttons). No framework, no inline SVG logos.
- `marko-mark.png` — the Marko brand mark (a smiling Markdown document). It has
  a transparent background, so it sits on the dark hero tile and in the header.
- `marko-window.png` — a real screenshot of the app window, copied from
  `../preview-native.png`. It is deliberately renamed because the repo's
  `.gitignore` excludes `preview-*.png`.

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
GitHub Release (currently `v1.4.1` / `Marko-1.4.1.dmg`). Update the version
strings in `index.html` when cutting a new release.
