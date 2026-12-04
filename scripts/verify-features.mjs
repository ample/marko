#!/usr/bin/env node
/* Feature checks for the HR input rule + smart-paste URL helper.
 *
 * mdToHtml() and linkTarget() are pure string -> string functions, so we slice
 * them out of index.html and run them in a bare vm: no browser, no DOM, no
 * build. DOM-dependent behaviour (the third-keystroke conversion, createLink
 * over a selection, markdown round-trip) is covered by the browser smoke test.
 * Run: node scripts/verify-features.mjs   (exit 0 = pass)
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

const ctx = vm.createContext({});
vm.runInContext(slice('/* ---------- markdown -> HTML', '/* ---------- DOM -> markdown'), ctx);
vm.runInContext(slice('/* ---------- link target (pure) ----------', '/* ---------- smart paste ----------'), ctx);
const { mdToHtml, linkTarget } = ctx;
assert.equal(typeof mdToHtml, 'function', 'mdToHtml not defined');
assert.equal(typeof linkTarget, 'function', 'linkTarget not defined');

const cases = [
  ['--- renders as a horizontal rule', () => {
    assert.match(mdToHtml('---\n'), /<hr>/);
  }],
  ['*** and ___ also render as rules', () => {
    assert.match(mdToHtml('***\n'), /<hr>/);
    assert.match(mdToHtml('___\n'), /<hr>/);
  }],
  ['dashes inside a word are not a rule', () => {
    const h = mdToHtml('word---more\n');
    assert.doesNotMatch(h, /<hr>/);
    assert.match(h, /<p>/);
  }],
  ['HR is full-width and minimal in CSS', () => {
    assert.match(html, /#doc hr \{ width:100%; border:0; border-top:1px solid var\(--line\);/);
  }],
  ['HR serializes back to ---', () => {
    assert.match(html, /if \(t === 'HR'\) return '---';/);
  }],
  ['third-marker keystroke is wired to the input rule', () => {
    assert.match(html, /if \(tryAutoRule\(e\.key\)\) \{ e\.preventDefault\(\); return; \}/);
    assert.match(html, /function tryAutoRule\(key\)/);
  }],
  ['paste bridge and settings bridge are exposed', () => {
    assert.match(html, /pasteText: text =>/);
    assert.match(html, /type:'settings'/);
  }],
  ['https URL passes through unchanged', () => {
    assert.equal(linkTarget('https://example.com/spec?a=1#b'), 'https://example.com/spec?a=1#b');
  }],
  ['surrounding whitespace is trimmed', () => {
    assert.equal(linkTarget('  https://example.com  '), 'https://example.com');
  }],
  ['bare domain gets an https:// prefix', () => {
    assert.equal(linkTarget('example.com/docs'), 'https://example.com/docs');
    assert.equal(linkTarget('www.example.com?x=1'), 'https://www.example.com?x=1');
  }],
  ['mailto / tel / relative / anchor URLs are allowed', () => {
    assert.equal(linkTarget('mailto:a@b.com'), 'mailto:a@b.com');
    assert.equal(linkTarget('tel:+15551234'), 'tel:+15551234');
    assert.equal(linkTarget('./notes.md'), './notes.md');
    assert.equal(linkTarget('#section'), '#section');
  }],
  ['unsafe schemes are never link targets', () => {
    assert.equal(linkTarget('javascript:alert(1)'), null);
    assert.equal(linkTarget('data:text/html,x'), null);
  }],
  ['plain text and multi-word strings are not URLs', () => {
    assert.equal(linkTarget('hello world'), null);
    assert.equal(linkTarget('just some prose.'), null);
    assert.equal(linkTarget('https://a.com/a b'), null);
    assert.equal(linkTarget(''), null);
    assert.equal(linkTarget(null), null);
  }],
];

let failed = 0;
for (const [name, check] of cases) {
  try { check(); console.log('  PASS  ' + name); }
  catch (e) { failed++; console.error('  FAIL  ' + name + '\n        ' + e.message); }
}
console.log(`\n${cases.length - failed}/${cases.length} feature checks passed`);
process.exit(failed ? 1 : 0);
