# Marko microsite

A self-contained static microsite for the Marko app. No build step, no package
manager, no framework.

## Files

- `index.html` — the entire site: inline CSS, inline JS (copy-to-clipboard
  buttons), and inline SVG for the Ample "a" mark and the Marko app icon.
- `marko-window.png` — a real screenshot of the app window, copied from
  `../preview-native.png`. It is deliberately renamed because the repo's
  `.gitignore` excludes `preview-*.png`.

The only remote dependency is the optional Space Mono web font from Google
Fonts; everything degrades cleanly to system fonts offline.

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
