#!/usr/bin/env node
/* Pure regression checks for the 1.10.0–1.10.2 editing-experience passes.
 *
 * The renderer block in index.html is pure string -> string, so it runs in a
 * bare vm with no DOM. Everything else here is an assertion on the source
 * (structure of the handlers, bridges and native guards). DOM-dependent
 * behaviour is covered by scripts/editing-qa.js in a real browser and by the
 * native --selftest. Run: node scripts/verify-editing.mjs  (exit 0 = pass)
 */
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import path from 'node:path';
import vm from 'node:vm';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const html = readFileSync(path.join(root, 'index.html'), 'utf8');
const swift = readFileSync(path.join(root, 'Marko.swift'), 'utf8');

const from = html.indexOf('/* ---------- markdown -> HTML');
const to = html.indexOf('/* ---------- DOM -> markdown');
assert.ok(from > 0 && to > from, 'renderer block markers missing');
const ctx = vm.createContext({});
vm.runInContext(html.slice(from, to), ctx);
const { mdToHtml, paragraphHtml, matchInputRule, normalizePasteText,
        hasBlockMarkdown, isListRestart } = ctx;
for (const f of ['mdToHtml', 'paragraphHtml', 'matchInputRule',
                 'normalizePasteText', 'hasBlockMarkdown', 'isListRestart']) {
  assert.equal(typeof ctx[f], 'function', f + ' missing from renderer block');
}

const cases = [];
const check = (name, fn) => cases.push([name, fn]);

/* ---- hard line breaks: render, serialize round-trip ---- */
check('hard break renders a visible marker + classed <br>', () => {
  const h = paragraphHtml(['abc  ', 'def']);
  assert.match(h, /class="hardbreak"/);
  assert.match(h, /<br class="hard">/);
  assert.doesNotMatch(h, / {2,}<br/);
});
check('soft break renders a plain <br> with no marker', () => {
  const h = paragraphHtml(['abc', 'def']);
  assert.equal(h, 'abc<br>def');
});
check('trailing backslash is also a hard break', () => {
  assert.match(paragraphHtml(['abc\\', 'def']), /<br class="hard">/);
});
check('mdToHtml honours two trailing spaces', () => {
  const h = mdToHtml('abc  \ndef\n');
  assert.match(h, /<br class="hard">/);
  assert.match(h, /class="hardbreak"/);
  assert.doesNotMatch(h, /abc {2,}/);
});
check('mdToHtml keeps ordinary wrapped lines as soft breaks', () => {
  assert.equal(mdToHtml('abc\ndef\n').trim(), '<p>abc<br>def</p>');
});

/* ---- ordered-list restarts ---- */
check('a deliberate 1. restart becomes a second <ol>', () => {
  const h = mdToHtml('1. a\n2. b\n\n1. x\n');
  assert.equal((h.match(/<ol/g) || []).length, 2);
  assert.match(h, /<ol start="1">/);
  assert.match(h, /<li>x<\/li>/);
});
check('a natural continuation stays one list', () => {
  assert.equal((mdToHtml('1. a\n\n2. b\n').match(/<ol/g) || []).length, 1);
});
check('loose unordered lists are still one list', () => {
  assert.equal((mdToHtml('- a\n\n- b\n\n- c\n').match(/<ul>/g) || []).length, 1);
});
check('a deliberate bullet restart becomes a second <ul>', () => {
  const h = mdToHtml('- a\n- b\n\n* c\n');
  assert.equal((h.match(/<ul/g) || []).length, 2);
  assert.match(h, /data-marko-restart="1"/);
  assert.match(h, /<li>c<\/li>/);
});
check('same bullet char across a blank line stays one list', () => {
  assert.equal((mdToHtml('* a\n\n* b\n').match(/<ul/g) || []).length, 1);
});
check('a bare marker is still an empty list item', () => {
  assert.match(mdToHtml('-\n'), /<ul><li>&nbsp;<\/li><\/ul>/);
  assert.match(mdToHtml('1.\n'), /<ol><li>&nbsp;<\/li><\/ol>/);
});
check('renderer emits no stray whitespace text nodes between blocks', () => {
  assert.doesNotMatch(mdToHtml('- a\n\n* b\n'), /<\/ul>\n<ul/);
  assert.doesNotMatch(mdToHtml('a\n\nb\n'), /<\/p>\n<p/);
});
check('an empty restarted list still makes two lists', () => {
  assert.equal((mdToHtml('- one\n\n*\n').match(/<ul/g) || []).length, 2);
  assert.equal((mdToHtml('1. a\n2. b\n\n1.\n').match(/<ol/g) || []).length, 2);
});
check('start=N still round-trips', () => assert.match(mdToHtml('3. three\n4. four\n'), /<ol start="3">/));

/* ---- one pure matcher for all marker input rules ---- */
/* Objects built inside a vm realm have a different prototype; compare fields,
   not whole objects (assert.deepEqual is strict about prototypes). */
check('matchInputRule covers headings 1-6', () => {
  for (const [marker, level] of [['#', 1], ['##', 2], ['######', 6]]) {
    const m = matchInputRule(marker);
    assert.equal(m.kind, 'heading');
    assert.equal(m.level, level);
  }
});
check('matchInputRule covers quote, bullets and ordered markers', () => {
  assert.equal(matchInputRule('>').kind, 'quote');
  assert.equal(matchInputRule('-').kind, 'ul');
  assert.equal(matchInputRule('*').kind, 'ul');
  const one = matchInputRule('1.'), three = matchInputRule('3)');
  assert.equal(one.kind, 'ol'); assert.equal(one.start, 1);
  assert.equal(three.kind, 'ol'); assert.equal(three.start, 3);
});
check('matchInputRule never fires mid-line or on an already-typed space', () => {
  assert.equal(matchInputRule('x*'), null);
  assert.equal(matchInputRule('## '), null);
  assert.equal(matchInputRule('- [x]'), null);
  assert.equal(matchInputRule(''), null);
});

/* ---- paste normalization is idempotent ---- */
check('normalizePasteText collapses CRLF and blank-line runs', () => {
  assert.equal(normalizePasteText('a\r\n\r\n\r\nb\n\n'), 'a\n\nb');
  assert.equal(normalizePasteText('\n\nhello\n\n'), 'hello');
  assert.equal(normalizePasteText('a\rb'), 'a\nb');
});
check('hasBlockMarkdown detects real blocks only', () => {
  assert.equal(hasBlockMarkdown('one\ntwo'), false);
  assert.equal(hasBlockMarkdown('- one\n- two'), true);
  assert.equal(hasBlockMarkdown('## Heading'), true);
  assert.equal(hasBlockMarkdown('a\n\nb'), true);
});
check('isListRestart only fires on a non-sequential number', () => {
  assert.equal(isListRestart('1. x', true, 1, 2), true);
  assert.equal(isListRestart('3. x', true, 1, 2), false);
  assert.equal(isListRestart('1. x', true, 1, 0), false);
  assert.equal(isListRestart('- x', false, 1, 2), false);
});

/* ---- structure of the editing surface ---- */
const included = (s, label) => check('source: ' + label, () => assert.ok(html.includes(s), label));
included('#doc .hardbreak::after', 'visible hard-break marker CSS');
included("e.key === 'Enter' && e.shiftKey", 'Shift+Enter is owned');
included('function splitBlock()', 'Enter splits a paragraph deterministically');
included('function insertHardBreak()', 'hard-break insertion');
included('function deleteHardBreakBeforeCaret()', 'one-press hard-break deletion');
included('function serializeContainer(', 'reusable DOM -> Markdown serializer');
included("c.classList.contains('hard')", 'hard breaks serialize to two spaces');
included('function clipboardMarkdown(', 'clipboard HTML is sanitized to Markdown');
included('function insertNodesAtCaret(', 'paste inserts whole blocks');
included('function normalizePasteText(', 'paste text normalization');
included('function tryInputRule()', 'single space input rule');
included('pasteHTML:', 'native HTML clipboard bridge');
included("addEventListener('beforeunload'", 'browser unsaved-changes guard');
included('function hasUnsavedChanges()', 'unsaved state exposed to the guard');
included('data-marko-restart', 'explicit list restarts are marked');
included('margin-top:-1.05em', 'adjacent lists have no phantom gap');
included('#doc li { margin:.22em 0; min-height:1em; }', 'empty li keeps a line box');
included("return out.join('');", 'renderer joins blocks without stray text nodes');
included('caretInNonEmpty(li)', 'fresh list item uses a non-breaking placeholder');
check('source: input rule never eagerly merges the new list', () => {
  assert.doesNotMatch(html, /caretIn\(li\);\s*mergeAdjacentLists\(\)/);
});
check('source: merge guard skips explicit restarts and preserves the caret', () => {
  const fn = html.slice(html.indexOf('function mergeAdjacentLists()'),
                        html.indexOf('/* ---------- deterministic Enter'));
  assert.match(fn, /data-marko-restart/);
  assert.match(fn, /caretOffset\(\)/);
  assert.match(fn, /restoreCaret\(saved\)/);
});

/* ---- native shell: quit/close guard + HTML paste ---- */
const inSwift = (s, label) => check('swift: ' + label, () => assert.ok(swift.includes(s), label));
inSwift('func applicationShouldTerminate(', 'quit guard exists');
inSwift('func dirtyWindows()', 'dirty windows are enumerated');
inSwift('saveMarkdownThenClose(', 'close defers until the save lands');
inSwift('public.html', 'Paste reads the HTML clipboard flavor');
inSwift('injectedQuitChoice', 'quit decision is testable without a modal');
inSwift('SELFTEST QUITGUARD', 'native selftest covers the quit guard');
inSwift('SELFTEST EDIT', 'native selftest covers the editing rules');

let failed = 0;
for (const [name, fn] of cases) {
  try { fn(); console.log('  PASS  ' + name); }
  catch (e) { failed++; console.error('  FAIL  ' + name + '\n        ' + e.message); }
}
console.log(`\n${cases.length - failed}/${cases.length} editing checks passed`);
process.exit(failed ? 1 : 0);
