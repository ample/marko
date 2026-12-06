#!/usr/bin/env node
/* Inline toolbar + link editor checks.
 *
 * Structural assertions on index.html / Marko.swift, plus the pure URL helpers
 * sliced into a bare vm (no browser, no build). DOM-dependent behaviour —
 * bubble positioning, selection preservation, edit/unlink round-trips — is
 * covered by the browser QA matrix and the native --selftest.
 * Run: node scripts/verify-inline.mjs   (exit 0 = pass)
 */
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import path from 'node:path';
import vm from 'node:vm';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const html = readFileSync(path.join(root, 'index.html'), 'utf8');
const swift = readFileSync(path.join(root, 'Marko.swift'), 'utf8');
const passed = [];
const check = (name, cond) => { assert.ok(cond, name); passed.push(name); };

function between(a, b) {
  const i = html.indexOf(a), j = html.indexOf(b, i);
  assert.ok(i > 0 && j > i, `markers not found: ${a} -> ${b}`);
  return html.slice(i, j);
}

const pill = between('<div id="pill">', '</div>');
const bubble = between('<div id="bubble"', '<div id="blockMenu"');
const blockMenu = between('<div id="blockMenu"', '<div class="panel" id="pInfo"');
const linkBox = between('<div id="linkBox"', '<div id="status"');

/* ---- 1. the pill is document-scoped only ---- */
check('pill has exactly 4 buttons', (pill.match(/<button/g) || []).length === 4);
check('pill carries no formatting actions', !pill.includes('data-act='));
check('pill keeps Copy Markdown + Copy File Path',
      pill.includes('data-copy="md"') && pill.includes('data-copy="path"'));
check('pill keeps Document info + More',
      pill.includes('id="mInfo"') && pill.includes('id="mMore"'));

/* ---- 2. formatting lives in the selection bubble + block menu ---- */
for (const a of ['b', 'i', 'code', 'strike', 'link']) {
  check(`bubble exposes ${a}`, bubble.includes(`data-act="${a}"`));
}
check('bubble has a block-format dropdown', bubble.includes('id="mBlock"'));
for (const a of ['h1', 'h2', 'h3', 'p', 'ul', 'ol', 'quote', 'pre']) {
  check(`block menu exposes ${a}`, blockMenu.includes(`data-act="${a}"`));
}
check('acts implements h2 and p',
      html.includes("h2: () => formatBlock('h2')") && html.includes("p: () => formatBlock('p')"));

/* ---- 3. link editor surface ---- */
check('link editor shows read-only link TEXT', linkBox.includes('<div id="linkText">'));
check('link editor has a URL input', linkBox.includes('<input id="linkUrl"'));
for (const id of ['linkApply', 'linkUnlink', 'linkCopy', 'linkOpen', 'linkCancel']) {
  check(`link editor has ${id}`, linkBox.includes(`id="${id}"`));
}
check('⌘K is bound in JS',
      html.includes("k === 'k'") && html.includes('openLinkEditor({focusUrl:true})'));
check('Escape dismisses inline surfaces',
      html.includes("k === 'escape'") && html.includes('hideBubble(); closeLinkBox();'));
check('clicking a rendered link opens the editor without autofocus',
      html.includes("openLinkEditor({anchor:a})"));

/* ---- 4. native shell wiring ---- */
check('link clicks cannot navigate the editor',
      swift.includes('decidePolicyFor n: WKNavigationAction') && swift.includes('.linkActivated'));
check('explicit Open is bridged to NSWorkspace', swift.includes('case "openLink"'));
check('Edit > Edit Link… owns ⌘K',
      /add\(editMenu, "Edit Link…", #selector\(editLink\), "k"/.test(swift));

/* ---- 5. URL allowlist: renderer and link editor must agree ---- */
const ctx = vm.createContext({});
vm.runInContext(between('/* ---------- markdown -> HTML', '/* ---------- DOM -> markdown'), ctx);
vm.runInContext(between('/* ---------- link target (pure) ----------',
                        '/* ---------- smart paste ----------'), ctx);
const { urlAllowed, safeUrl, linkTarget, mdToHtml } = ctx;

for (const u of ['https://example.com/x', 'http://x.test', 'ftp://files.test/a',
                 'mailto:a@b.test', 'tel:+15551234', '#section',
                 '/local/path', './rel.md', '../up.md']) {
  check(`href survives render + editor: ${u}`,
        urlAllowed(u) && safeUrl(u) === u && linkTarget(u) === u);
}
for (const u of ['javascript:alert(1)', 'data:text/html,x', 'https://exa mple.com']) {
  check(`unsafe href rejected: ${u}`, !urlAllowed(u) && linkTarget(u) === null);
}
check('ftp link renders as a real anchor',
      mdToHtml('[x](ftp://files.test/a)').includes('<a href="ftp://files.test/a">'));
check('javascript link is neutralised to #',
      mdToHtml('[x](javascript:alert(1))').includes('<a href="#">'));

console.log(`verify-inline: ${passed.length} checks passed`);
