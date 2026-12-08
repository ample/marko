#!/usr/bin/env node
/* CommonMark conformance guard for Marko's editing surface.
 *
 * Markdown is a BLOCK model: headings, lists, quotes, code, tables and hr are
 * blocks, and a paragraph or heading may only contain INLINE content. The
 * editor's DOM must never be able to show a structure that Markdown cannot
 * express (e.g. an H2 on the same line as regular text).
 *
 * mdToHtml() is pure string -> string, so it runs in a bare vm with no DOM.
 * Everything else here is an assertion on the source of the guard itself.
 * DOM-dependent round trips are covered by scripts/editing-qa.js.
 *
 * Run: node scripts/verify-markdown-spec.mjs   (exit 0 = pass)
 */
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import path from 'node:path';
import vm from 'node:vm';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const html = readFileSync(path.join(root, 'index.html'), 'utf8');

const from = html.indexOf('/* ---------- markdown -> HTML');
const to = html.indexOf('/* ---------- DOM -> markdown');
assert.ok(from > 0 && to > from, 'renderer block markers missing');
const ctx = vm.createContext({});
vm.runInContext(html.slice(from, to), ctx);
const { mdToHtml } = ctx;
assert.equal(typeof mdToHtml, 'function', 'mdToHtml missing');

/* Tiny HTML scanner: is any block element nested inside a paragraph/heading?
   Void elements are never pushed; <li> and <blockquote> are legal parents. */
const INLINE_ONLY = /^(p|div|h[1-6])$/;
const BLOCKS = /^(p|div|h[1-6]|ul|ol|pre|table|blockquote|hr)$/;
const VOID = /^(br|img|input|hr|meta|link|area|base|col|embed|param|source|track|wbr)$/;
function hasNestedBlock(src) {
  const stack = [];
  const re = /<(\/?)([a-z][a-z0-9]*)\b[^>]*?(\/?)>/gi;
  let m;
  while ((m = re.exec(src))) {
    const [, closing, rawTag, selfClose] = m;
    const tag = rawTag.toLowerCase();
    if (closing) {
      for (let i = stack.length - 1; i >= 0; i--) {
        if (stack[i] === tag) { stack.length = i; break; }
      }
    } else if (!selfClose && !VOID.test(tag)) {
      stack.push(tag);
      if (BLOCKS.test(tag) && stack.slice(0, -1).some(t => INLINE_ONLY.test(t))) return true;
    }
  }
  return false;
}

const cases = [];
const check = (name, fn) => cases.push([name, fn]);

/* ---- renderer never emits nested blocks ---- */
const corpus = [
  '## Heading\n',
  '# H1\n\nParagraph with **bold** and *em* and `code` and [link](https://x.com).\n',
  '- one\n- two\n- three\n',
  '1. one\n2. two\n',
  '> quote line\n',
  '---\n',
  '```js\nconst x = 1;\n```\n',
  'line one  \nline two\n',
  '| a | b |\n| --- | --- |\n| 1 | 2 |\n',
  '- item\n\n  continued\n',
  '## **bold heading**\n',
  '- a\n\n* b\n',
  '- \n',
  '*em* **strong** ~~strike~~\n',
  '## Heading\n\ntext\n',
  'a\n\nb\n',
  '- [ ] task\n- [x] done\n',
  '1. a\n2. b\n\n1. x\n',
];
for (const md of corpus) {
  check('no nested block: ' + JSON.stringify(md.slice(0, 34)), () => {
    assert.equal(hasNestedBlock(mdToHtml(md)), false, mdToHtml(md));
  });
}

/* ---- headings are always their own block ---- */
check('a heading followed by text is two sibling blocks', () => {
  assert.equal(mdToHtml('## Heading\n\nplain text\n'),
    '<h2>Heading</h2><p>plain text</p>');
});
check('inline formatting INSIDE a heading is allowed', () => {
  assert.equal(mdToHtml('## **bold**\n'), '<h2><strong>bold</strong></h2>');
});
check('no heading can appear inside a paragraph', () => {
  const h = mdToHtml('text\n\n## Heading\n');
  assert.doesNotMatch(h, /<p[^>]*>[^<]*<h[1-6]/);
});

/* ---- an empty list item is written as valid CommonMark ---- */
check('"- " is a valid empty list item', () => {
  assert.match(mdToHtml('- \n'), /<ul><li>&nbsp;<\/li><\/ul>/);
  assert.match(mdToHtml('1. \n'), /<ol><li>&nbsp;<\/li><\/ol>/);
});
/* ---- the live editor has a structural guard ---- */
const inSource = (s, label) => check('source: ' + label, () =>
  assert.ok(html.includes(s), label));
inSource('function hasNestedBlock()', 'nested-block detector exists');
inSource('function sanitizeBlockStructure()', 'block-structure repair exists');
inSource('function hasForeignStructure()', 'foreign inline-style detector exists');
inSource("doc.querySelectorAll('font, span, [style]')", 'fake headings are detected');
inSource('renderLayouts();                 /* table widths are out-of-band metadata */',
  'table widths survive a repair');
inSource("doc.addEventListener('input', () => { sanitizeBlockStructure();",
  'repair runs on every native edit');
inSource("doc.addEventListener('drop', () => { setTimeout(sanitizeBlockStructure, 0); });",
  'native drag/drop is repaired too');
inSource("out = out.replace(/^([ \\t]*)([-*+]|\\d+\\.)$/gm, '$1$2 ');",
  'empty list items are written with a trailing space');

/* formatBlock must not delegate to execCommand, which is what nests a heading
   inside a <p> on a partial selection in WebKit. */
check('formatBlock does not use execCommand', () => {
  const start = html.indexOf('function formatBlock(tag) {');
  assert.ok(start > 0, 'formatBlock missing');
  const body = html.slice(start, html.indexOf('\n}', start))
    .replace(/\/\*[\s\S]*?\*\//g, '');   // the comment explains the old bug
  assert.doesNotMatch(body, /execCommand/);
  assert.match(body, /b\.replaceWith\(n\)/);
});

let failed = 0;
for (const [name, fn] of cases) {
  try { fn(); console.log('  PASS  ' + name); }
  catch (e) { failed++; console.error('  FAIL  ' + name + '\n        ' + e.message); }
}
console.log(`\n${cases.length - failed}/${cases.length} Markdown spec checks passed`);
process.exit(failed ? 1 : 0);
