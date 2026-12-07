#!/usr/bin/env node
// Verifier: Bear-style checkboxes, hanging indent, and the "- [ ]" input rule.
import fs from 'node:fs';
import vm from 'node:vm';

const P = new URL('../index.html', import.meta.url).pathname;
const html = fs.readFileSync(P, 'utf8');
let pass = 0, fail = 0;
const check = (name, ok, extra = '') => {
  console.log(`${ok ? '  PASS' : '  FAIL'}  ${name}${extra ? ' — ' + extra : ''}`);
  ok ? pass++ : fail++;
};

function between(a, b) {
  const i = html.indexOf(a), j = html.indexOf(b);
  if (i < 0 || j < 0 || j <= i) throw new Error('slice markers missing');
  return html.slice(i, j);
}
const ctx = vm.createContext({ console });
vm.runInContext(between('/* ---------- markdown -> HTML', '/* ---------- DOM -> markdown'), ctx);

// ---- renderer: task markup with no inline spacer ----
const t1 = ctx.mdToHtml('- [ ] Alpha\n');
check('task has class + checkbox, no leading spacer',
  /<li class="task"><input type="checkbox">Alpha<\/li>/.test(t1), t1.trim());
const t2 = ctx.mdToHtml('- [x] Done\n');
check('checked task keeps checked attribute',
  /<li class="task"><input type="checkbox" checked>Done<\/li>/.test(t2), t2.trim());
check('plain list item unchanged', /<li>plain<\/li>/.test(ctx.mdToHtml('- plain\n')));

// ---- CSS: custom Bear-like checkbox ----
check('native checkbox appearance suppressed',
  /#doc li\.task input\[type=checkbox\]\s*\{[^}]*-webkit-appearance:none;\s*appearance:none/.test(html));
check('checkbox inherits document font-size (em sizing)',
  /#doc li\.task input\[type=checkbox\]\s*\{[^}]*font-size:inherit/.test(html));
check('checkbox ~1em with rounded corners',
  /width:1\.05em;\s*height:1\.05em/.test(html) && /border-radius:\.3em/.test(html));
check('muted border token in both themes',
  (html.match(/--task-border:/g) || []).length === 2 &&
  /--task-border:#9aa0a6/.test(html) && /--task-border:#6e7177/.test(html));
check('accent checkmark via data URI',
  /--task-check:url\("data:image\/svg\+xml/.test(html) &&
  /background-image:var\(--task-check\)/.test(html));
check('checked state fills with accent',
  /input\[type=checkbox\]:checked\s*\{[^}]*background-color:var\(--accent\)/.test(html));
check('focus-visible ring', /input\[type=checkbox\]:focus-visible/.test(html));

// ---- CSS: hanging indent for wrapped lines ----
check('task li reserves a text column',
  /#doc li\.task\s*\{[^}]*padding-left:1\.6em;[^}]*position:relative/.test(html) &&
  /#doc li\.task\s*\{[^}]*list-style:none/.test(html));
check('checkbox is out of flow in the gutter',
  /#doc li\.task input\[type=checkbox\]\s*\{[^}]*position:absolute;[^}]*left:0/.test(html));
check('plain list marker still styled', /#doc li::marker\s*\{[^}]*color:var\(--accent\)/.test(html));

// ---- input rule ----
check('tryAutoTask defined and gated on ]',
  /function tryAutoTask\(key\)\s*\{\s*if \(key !== '\]'\) return false;/.test(html));
const NBSP_RULE = "const m = /^[ \\t\\u00a0]*\\[([ xX\\u00a0]?)$/.exec(a.nodeValue);";
check('input rule tolerates non-breaking spaces', html.includes(NBSP_RULE), NBSP_RULE);
check('only converts a fresh, non-task list item',
  /if \(!li \|\| li\.classList\.contains\('task'\)\) return false;/.test(html) &&
  /li\.textContent !== a\.nodeValue/.test(html));
check('adds task class and a real checkbox',
  /li\.classList\.add\('task'\)/.test(html) &&
  /cb\.type = 'checkbox'/.test(html) &&
  /m\[1\]\.toLowerCase\(\) === 'x'/.test(html));
check('input rule pushes history before and after',
  /function tryAutoTask[\s\S]*?pushHistory\(\);[\s\S]*?markChanged\(\);[\s\S]*?pushHistory\(\);/.test(html));
check('] wired into keydown before auto-rule',
  /if \(e\.key === '\]' && tryAutoTask\('\]'\)\) \{ e\.preventDefault\(\); return; \}/.test(html));

// ---- Enter continues the checklist ----
check('Enter on a task item creates the next checkbox',
  /e\.key === 'Enter' && li\.classList\.contains\('task'\)/.test(html) &&
  /nli\.className = 'task'/.test(html) &&
  /li\.after\(nli\)/.test(html));
check('Enter carries trailing text into the new item',
  /tail\.extractContents\(\)/.test(html) && /nli\.appendChild\(frag\)/.test(html));
check('Enter places caret after the new checkbox',
  /rr\.setStart\(tn, 0\)/.test(html));

// ---- serialization unchanged ----
check('listMd still emits [ ] / [x]',
  /cb\.checked \? '\[x\] ' : '\[ \] '/.test(html));
check('checkbox toggle still reflects into attribute',
  /cb\.setAttribute\('checked', ''\)/.test(html));

console.log(`\n${fail ? 'VERDICT: FAIL' : 'VERDICT: PASS'} — ${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
