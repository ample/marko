#!/usr/bin/env node
/* Renderer regression tests for Markdown lists.
 *
 * mdToHtml() is pure string -> string, so we extract just the renderer block
 * from index.html and run it in a bare vm: no browser, no DOM, no build needed.
 * Run: node scripts/verify-lists.mjs   (exit 0 = pass)
 *
 * These cover the v1.4.1 bug where a loose list (blank lines between items) or
 * a hard-wrapped item rendered as one <ul> per bullet plus a flush-left <p>
 * continuation, which outdented past the bullet marker.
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
assert.ok(from > 0 && to > from, 'renderer block markers not found in index.html');

const ctx = vm.createContext({});
vm.runInContext(html.slice(from, to), ctx);
const { mdToHtml } = ctx;
assert.equal(typeof mdToHtml, 'function', 'mdToHtml not defined in renderer block');

const count = (s, re) => (s.match(re) || []).length;
const render = src => mdToHtml(src).replace(/\n/g, '');

const cases = [
  ['tight list stays one list', '- one\n- two\n', h => {
    assert.equal(count(h, /<ul>/g), 1);
    assert.equal(count(h, /<li>/g), 2);
    assert.equal(count(h, /<p>/g), 0);
  }],
  ['loose list (blank lines between items) stays one list', '- one\n\n- two\n\n- three\n', h => {
    assert.equal(count(h, /<ul>/g), 1, 'blank lines must not split the list');
    assert.equal(count(h, /<li>/g), 3);
  }],
  ['hard-wrapped item with blank line + indented continuation', `- The Factory KB stores context-labeled judgment:\n\n  given this audience, what was rejected, and why\n  (\`references.md\`, \`exemplars.md\`, \`records/README.md\`).\n\n- Second bullet.\n\n- Third bullet.\n`, h => {
    assert.equal(count(h, /<ul>/g), 1, 'wrapped item must not create a second <ul>');
    assert.equal(count(h, /<li>/g), 3);
    assert.equal(count(h, /<p>/g), 0, 'continuation must not become a flush-left <p>');
    assert.match(h, /<code>references\.md<\/code>/);
    assert.match(h, /<code>exemplars\.md<\/code>/);
    assert.match(h, /<code>records\/README\.md<\/code>/);
    assert.match(h, /judgment: given this audience/, 'continuation joined into the item');
  }],
  ['flush-left paragraph after a blank line ends the list', '- one\n- two\n\nA paragraph after.\n\n## Heading\n', h => {
    assert.equal(count(h, /<ul>/g), 1);
    assert.equal(count(h, /<li>/g), 2);
    assert.equal(count(h, /<p>/g), 1);
    assert.equal(count(h, /<h2>/g), 1);
  }],
  ['ordered list keeps start=N', '3. three\n4. four\n', h => {
    assert.match(h, /<ol start="3">/);
    assert.equal(count(h, /<li>/g), 2);
  }],
  ['ul -> ol boundary makes two lists', '- a\n1. one\n', h => {
    assert.equal(count(h, /<ul>/g), 1);
    assert.equal(count(h, /<ol/g), 1);
  }],
  ['task list checkboxes survive', '- [x] done\n- [ ] todo\n', h => {
    assert.equal(count(h, /<input type="checkbox" checked>/g), 1);
    assert.equal(count(h, /<input type="checkbox">/g), 1);
  }],
  ['adjacent code spans keep their own <code> elements', '- Compare `a.md`, `b.md`, `c.md`.\n', h => {
    assert.equal(count(h, /<code>/g), 3);
  }],
];

let failed = 0;
for (const [name, src, check] of cases) {
  try { check(render(src)); console.log('  PASS  ' + name); }
  catch (e) { failed++; console.error('  FAIL  ' + name + '\n        ' + e.message); }
}
console.log(`\n${cases.length - failed}/${cases.length} renderer checks passed`);
process.exit(failed ? 1 : 0);
