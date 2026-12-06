#!/usr/bin/env node
/* Copy-action checks for the toolbar: whole-file raw Markdown + file path.
 *
 * copyText / copyMarkdown / copyPath are pure enough to run in a bare vm with
 * stubs: no browser, no clipboard, no build. The browser QA matrix covers
 * byte-for-byte source fidelity, dirty serialization, selection preservation
 * and the real Clipboard API; `--selftest` covers the native NSPasteboard
 * bridge. This suite guards the routing and the failure reporting in CI.
 * Run: node scripts/verify-copy.mjs   (exit 0 = pass)
 */
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import path from 'node:path';
import vm from 'node:vm';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const html = readFileSync(path.join(root, 'index.html'), 'utf8');

function slice(fromMarker, toMarker) {
  const from = html.indexOf(fromMarker), to = html.indexOf(toMarker);
  assert.ok(from > 0 && to > from, `block markers not found: ${fromMarker} -> ${toMarker}`);
  return html.slice(from, to);
}

const block = slice('/* ---------- copy: raw Markdown source / file path',
                    '/* ---------- list input rules');
const passed = [];
const check = (name, cond) => { assert.ok(cond, name); passed.push(name); };

/* ---- minimal DOM / bridge stubs ---- */
const posted = [];
let written = [];
let clipboardRejects = false;
let execCopyResult = true;
let lastTextarea = null;
const statusEl = { textContent: '' };

const ctx = {
  NATIVE: true,
  cur: null,
  doc: { innerHTML: '' },
  getMarkdown: () => '',
  window: {
    webkit: { messageHandlers: { native: { postMessage: m => posted.push(m) } } },
    getSelection: () => ({ rangeCount: 0, removeAllRanges() {}, addRange() {} })
  },
  navigator: {
    clipboard: {
      writeText: t => clipboardRejects
        ? Promise.reject(new Error('clipboard blocked'))
        : (written.push(String(t)), Promise.resolve())
    }
  },
  document: {
    querySelector: () => statusEl,
    createElement: () => {
      lastTextarea = {
        value: '', style: {}, setAttribute() {}, select() {}, remove() {}
      };
      return lastTextarea;
    },
    body: { appendChild() {} },
    execCommand: () => {
      if (lastTextarea) lastTextarea.copiedValue = lastTextarea.value;
      return execCopyResult;
    }
  },
  setTimeout: () => 0,          // flash timers never fire in this harness
  clearTimeout: () => {}
};
vm.createContext(ctx);
vm.runInContext('const $ = s => document.querySelector(s);', ctx);
vm.runInContext(block, ctx);

const tick = () => new Promise(r => setImmediate(r));
const SOURCE = '# The Factory\n\n- one\n- two\n\n`code.md`\n';
const PATH = '/Users/tcmacdonald/Downloads/the-factory.md';

/* ---- 1. native app: raw Markdown goes to the pasteboard bridge ---- */
ctx.NATIVE = true;
ctx.cur = PATH;
ctx.doc.innerHTML = '<h1>The Factory</h1>';
ctx.getMarkdown = () => SOURCE;
posted.length = 0; written = []; statusEl.textContent = '';
vm.runInContext('copyMarkdown();', ctx);
check('native copyMarkdown posts {type:copy} with byte-exact raw Markdown',
      posted.length === 1 && posted[0].type === 'copy' && posted[0].text === SOURCE);
check('native copyMarkdown never uses the browser clipboard', written.length === 0);
check('native copyMarkdown confirms in the status', statusEl.textContent.includes('Copied Markdown'));

posted.length = 0; statusEl.textContent = '';
vm.runInContext('copyPath();', ctx);
check('native copyPath posts the exact file path',
      posted.length === 1 && posted[0].text === PATH);
check('copyPath copies the path, not the document text', posted[0].text !== SOURCE);
check('native copyPath confirms in the status', statusEl.textContent.includes('Copied path'));

/* ---- 2. guards: no file open / empty document ---- */
ctx.cur = null;
ctx.doc.innerHTML = '';
ctx.getMarkdown = () => '';
posted.length = 0; statusEl.textContent = '';
vm.runInContext('copyPath();', ctx);
check('no-file: path copy is guarded and writes nothing',
      posted.length === 0 && written.length === 0 && statusEl.textContent.includes('No file path'));
posted.length = 0; statusEl.textContent = '';
vm.runInContext('copyMarkdown();', ctx);
check('empty document: copy is guarded and writes nothing',
      posted.length === 0 && statusEl.textContent.includes('Nothing to copy'));

/* ---- 3. browser mode: exact Markdown to the Clipboard API ---- */
ctx.NATIVE = false;
ctx.cur = PATH;
ctx.getMarkdown = () => SOURCE;
clipboardRejects = false;
posted.length = 0; written = []; statusEl.textContent = '';
vm.runInContext('copyMarkdown();', ctx);
check('browser copy writes exact raw Markdown', written.length === 1 && written[0] === SOURCE);
check('browser copy never posts to the native bridge', posted.length === 0);
check('browser copy confirms in the status', statusEl.textContent.includes('Copied Markdown'));

/* ---- 4. rejected Clipboard API + failed execCommand = honest failure ---- */
clipboardRejects = true;
execCopyResult = false;
posted.length = 0; written = []; statusEl.textContent = '';
vm.runInContext('copyMarkdown();', ctx);
await tick();
check('both copy paths failing reports "Copy failed", not a false success',
      statusEl.textContent.includes('Copy failed'));

/* ---- 5. rejected Clipboard API + working execCommand = success ---- */
clipboardRejects = true;
execCopyResult = true;
statusEl.textContent = '';
vm.runInContext('copyMarkdown();', ctx);
await tick();
check('successful execCommand fallback still confirms',
      statusEl.textContent.includes('Copied Markdown'));
check('fallback passes the exact source text to the OS copy',
      lastTextarea && lastTextarea.copiedValue === SOURCE);

/* ---- 6. copy actions must never mutate the document ---- */
check('copy block never marks the document dirty or pushes undo history',
      !/markChanged|pushHistory|saveTimer\s*=/.test(block));

console.log(`verify-copy: ${passed.length} checks passed`);
