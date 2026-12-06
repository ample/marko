#!/usr/bin/env node
// Verifier: native Format menu, overflow hidden in native, out-of-band table widths, icon grid.
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import vm from 'node:vm';
import { execSync } from 'node:child_process';

const ROOT = new URL('..', import.meta.url).pathname;
const html = fs.readFileSync(path.join(ROOT, 'index.html'), 'utf8');
const swift = fs.readFileSync(path.join(ROOT, 'Marko.swift'), 'utf8');
let pass = 0, fail = 0;
const check = (name, ok, extra = '') => {
  console.log(`${ok ? '  PASS' : '  FAIL'}  ${name}${extra ? ' — ' + extra : ''}`);
  ok ? pass++ : fail++;
};

// ---------- Format menu (collapsed-caret block formatting) ----------
check('Format menu exists', /let fmtMenu = NSMenu\(title: "Format"\)/.test(swift));
const acts = [...swift.matchAll(/\("([^"]+)", "(h1|h2|h3|p|ul|ol|quote|pre)"\)/g)].map(m => m[2]);
check('8 block acts wired', acts.length === 8 && new Set(acts).size === 8, acts.join(','));
check('menu items carry representedObject', /item\.representedObject = act/.test(swift));
check('selector formatFromMenu', /#selector\(formatFromMenu\(_\:\)\)/.test(swift));
check('action evals menuFormat', /menuFormat\('\\\(act\)'\)/.test(swift));
check('JS menuFormat focuses editor first', /function menuFormat\(act\) \{ doc\.focus\(\); runAct\(act\); \}/.test(html));
check('runAct still marks dirty + history', /suppressUntil = Date\.now\(\) \+ 350;[\s\S]*?markChanged\(\); pushHistory\(\);/.test(html));

// ---------- overflow panel: native hides it, browser keeps it ----------
check('native hides the ⋮ button', /if \(NATIVE\) \$\('#mMore'\)\.hidden = true;/.test(html));
check('browser mode keeps the ⋮ button', !/if \(!NATIVE\) \$\('#mMore'\)\.hidden = true;/.test(html));
check('hidden pill buttons actually disappear', /#pill button\[hidden\] \{ display:none; \}/.test(html));
check('browser File actions still present', /id="doOpen"/.test(html) && /id="doReload"/.test(html));
check('browser Format grid still present', /id="pMore"[\s\S]*?data-act="h1"/.test(html));

// ---------- column widths: presentation only, never document content ----------
check('table layout fixed', /#doc table \{[^}]*table-layout:fixed/.test(html));
check('grip lives outside #doc', html.indexOf('<div id="colGrip">') > html.indexOf('id="stage"'));
check('grip CSS does not scale with zoom', /#colGrip \{[^}]*position:fixed/.test(html));
check('loadDoc requests saved layout', /doc\.innerHTML = text\.trim\(\) \? mdToHtml\(text\) : '';\s*\n\s*requestLayout\(path\);/.test(html));
check('undo/redo re-applies layout', /doc\.innerHTML = st\.html;\s*\n\s*renderLayouts\(\);/.test(html));
check('Save As re-keys layout', /document\.title = path\.split\('\/'\)\.pop\(\); requestLayout\(path\);/.test(html));
check('Native.applyLayout bridge', /applyLayout: \(path, data\) => applyLayout\(path, data\)/.test(html));
check('renderer ignores width in cells', /const rowCells = tr => \[\.\.\.tr\.children\][\s\S]*?inlineMd\(c\)/.test(html));
check('no colgroup inserted into contenteditable', !/insertTable|colgroup|createElement\('col'\)/.test(html));
check('snapshot emits [] not null (UserDefaults-safe)',
  /if \(!ths\.length \|\| !ths\.some\(th => th\.style\.width\)\) return \[\];/.test(html));
check('resize does not mark document dirty',
  /document\.addEventListener\('mouseup'[\s\S]*?persistLayout\(cur, layoutSnapshot\(\)\);[\s\S]*?dragState = null;/.test(html)
  && !/persistLayout\([\s\S]{0,80}markChanged\(\)/.test(html));
check('persist never touches pushHistory', !/persistLayout\([\s\S]{0,120}pushHistory\(\)/.test(html));

// ---------- Swift bridge ----------
check('bridge handles layoutGet', /case "layoutGet":/.test(swift));
check('bridge handles layoutSet', /case "layoutSet":/.test(swift));
check('widths stored under MarkoTableLayouts', (swift.match(/MarkoTableLayouts/g) || []).length >= 3);
check('reply is JSON-safe', /JSONSerialization\.data\(withJSONObject/.test(swift));
check('reply goes through Native.applyLayout', /window\.Native\.applyLayout\(\\\(lit\), \\\(json\)\)/.test(swift));

// ---------- icon grid ----------
// *.iconset/ is gitignored, so a clean CI checkout has only Marko.icns.
// Derive the iconset from the committed asset instead of requiring the intermediates.
let iconDir = path.join(ROOT, 'Marko.iconset');
if (!fs.existsSync(path.join(iconDir, 'icon_512x512@2x.png'))) {
  try {
    const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'marko-icon-'));
    iconDir = path.join(tmp, 'icons.iconset');
    execSync(`iconutil -c iconset "${path.join(ROOT, 'Marko.icns')}" -o "${iconDir}"`,
             { stdio: 'pipe' });
  } catch (e) {
    check('icon source available', false, 'cannot extract Marko.icns: ' + e.message);
  }
}
const iconFiles = [
  'icon_16x16.png', 'icon_16x16@2x.png',
  'icon_32x32.png', 'icon_32x32@2x.png',
  'icon_128x128.png', 'icon_128x128@2x.png',
  'icon_256x256.png', 'icon_256x256@2x.png',
  'icon_512x512.png', 'icon_512x512@2x.png',
];
check('all 10 iconset sizes present', iconFiles.every(n => {
  const f = path.join(iconDir, n);
  return fs.existsSync(f) && fs.statSync(f).size > 0;
}));
check('Marko.icns exists', fs.existsSync(path.join(ROOT, 'Marko.icns')));
check('build.sh copies the icon', /cp index\.html Marko\.icns/.test(fs.readFileSync(path.join(ROOT, 'build.sh'), 'utf8')));
try {
  const png = execSync(`sips -g pixelWidth -g pixelHeight "${iconDir}/icon_512x512@2x.png"`).toString();
  check('1024 master size', /pixelWidth: 1024/.test(png) && /pixelHeight: 1024/.test(png));
} catch (e) {
  check('1024 master size', false, String(e));
}

console.log(`\n${fail ? 'VERDICT: FAIL' : 'VERDICT: PASS'} — ${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
