#!/usr/bin/env node
// Verifier for: task-list bullets suppressed, document-info popover, checkbox toggle persistence.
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

// --- renderer: mdToHtml is pure string -> string ---
const ctx = vm.createContext({ console });
vm.runInContext(between('/* ---------- markdown -> HTML', '/* ---------- DOM -> markdown'), ctx);

const plain = ctx.mdToHtml('- a normal bullet\n');
check('normal bullet has no task class', /<li>a normal bullet<\/li>/.test(plain), plain.trim());

const unchecked = ctx.mdToHtml('- [ ] Get Tommy\'s last name\n');
check('unchecked task -> li.task', /<li class="task">/.test(unchecked), unchecked.trim());
check('unchecked task -> empty checkbox', /<input type="checkbox">/.test(unchecked));
check('unchecked task has no unclassed li', !/<li>/.test(unchecked));

const checked = ctx.mdToHtml('- [x] Confirmed\n');
check('checked task -> li.task', /<li class="task">/.test(checked), checked.trim());
check('checked task -> checked attribute', /<input type="checkbox" checked>/.test(checked));

const mixed = ctx.mdToHtml('- plain\n- [ ] task\n- [X] done\n');
check('mixed list: exactly 2 task li', (mixed.match(/<li class="task">/g) || []).length === 2);
check('mixed list: exactly 1 plain li', (mixed.match(/<li>/g) || []).length === 1);

const arc = ctx.mdToHtml('| Item | Detail |\n| --- | --- |\n| Guest | Tommy |\n');
check('tables still render', /<table>/.test(arc) && /<th>/.test(arc));

// --- CSS ---
check('task suppress list marker', /#doc li\.task\s*\{[^}]*list-style:none/.test(html));
check('task shifts into bullet slot', /#doc li\.task\s*\{[^}]*margin-left:-1\.5em/.test(html));
check('info popover has stat blocks', /#pInfo \.statNum/.test(html) && /#pInfo \.stats/.test(html));
check('info popover has path + copy affordances', /#pInfo \.fileDir/.test(html) && /#pInfo \.iconBtn/.test(html));
check('hidden copy button stays hidden', /#pInfo \.iconBtn\[hidden\]\s*\{[^}]*display:none/.test(html));

// --- shortDir is pure ---
const dctx = vm.createContext({});
vm.runInContext(between('function shortDir(p)', 'function updateInfo()'), dctx);
check('absolute home path -> ~', dctx.shortDir('/Users/tcmacdonald/Downloads/Brief.md') === '~/Downloads');
check('home root -> ~', dctx.shortDir('/Users/tcmacdonald/Brief.md') === '~');
check('non-home path unchanged', dctx.shortDir('/Volumes/Work/Brief.md') === '/Volumes/Work');
check('no file -> empty', dctx.shortDir('') === '' && dctx.shortDir(null) === '');

// --- info popover markup ---
check('shows filename, not full path', /id="iName"/.test(html) && /id="iDir"/.test(html));
check('no single-string stats blob', !/Words<\/span> <span id="iWords">[\s\S]*Characters<\/span>/.test(html));
check('copy button wired to copyPath', /\$\('#iCopy'\)\.onclick = \(\) => copyPath\(\);/.test(html));
check('full path only in clipboard helper', /copyText\(cur, 'path to clipboard'\)/.test(html));
check('updateInfo uses basename', /\$\('#iName'\)\.textContent = cur \? cur\.split\('\/'\)\.pop\(\) : 'Untitled'/.test(html));

// --- checkbox toggle persistence ---
check('change handler reflects checked into attribute',
  /cb\.setAttribute\('checked', ''\)/.test(html) && /cb\.removeAttribute\('checked'\)/.test(html));
check('change handler marks dirty + history',
  /markChanged\(\); pushHistory\(\);/.test(html));
check('serializer still reads checkbox state',
  /querySelectorAll\('input\[type=checkbox\]'\)/.test(html) && /cb\.checked \? '\[x\] ' : '\[ \] '/.test(html));

console.log(`\n${fail ? 'VERDICT: FAIL' : 'VERDICT: PASS'} — ${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
