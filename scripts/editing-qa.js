/* Browser-side QA harness for Marko's editing experience.
 *
 * Load index.html in a real browser (file:// is fine) and evaluate this whole
 * file in the page. It simulates real keystrokes (KeyboardEvent + execCommand,
 * honouring defaultPrevented) and asserts the rendered DOM and the serialized
 * Markdown. Exit is the returned object, not a shell code — CI uses the pure
 * vm verifier verify-editing.mjs; this harness covers DOM-dependent behaviour.
 *
 * Covers the editing complaints that motivated the 1.10.0 pass, plus the
 * 1.10.1 caret regression for a list typed below an existing list:
 *   1. Enter vs Shift+Enter determinism + visible hard breaks
 *   2. copy/paste of list items never accumulates whitespace
 *   3. unsaved-changes guard (browser side; native side is --selftest)
 *   4. ## / > input rules
 *   5. "1." list markers and a second ordered list below an existing one
 *   6. a new bullet list below an existing one keeps its caret (1.10.1)
 *   7. adjacent lists are flush and an empty bullet is always painted (1.10.2)
 *   8. CommonMark block invariants (1.10.3)
 */
(() => {
  const q = window.__qa = {};
  const d = document.querySelector('#doc');
  // Never let the autosave debounce reach the (stubbed) file API mid-test.
  window.fetch = () => Promise.resolve({ ok: false, status: 0, json: () => Promise.resolve({}) });

  q.reset = (md) => {
    Native.load('/tmp/marko-qa.md', md || '', null);
    d.focus();
    const r = document.createRange(); r.selectNodeContents(d); r.collapse(false);
    const s = getSelection(); s.removeAllRanges(); s.addRange(r);
    clearTimeout(saveTimer);
  };
  q.textNodes = () => {
    const w = document.createTreeWalker(d, NodeFilter.SHOW_TEXT), a = [];
    let n; while ((n = w.nextNode())) a.push(n);
    return a;
  };
  q.setCaret = (n, off) => {
    d.focus();
    const r = document.createRange(); r.setStart(n, off); r.collapse(true);
    const s = getSelection(); s.removeAllRanges(); s.addRange(r);
  };
  q.caretLast = () => {
    const a = q.textNodes();
    if (a.length) q.setCaret(a[a.length - 1], a[a.length - 1].nodeValue.length);
    else {
      d.focus();
      const r = document.createRange(); r.selectNodeContents(d); r.collapse(false);
      const s = getSelection(); s.removeAllRanges(); s.addRange(r);
    }
  };
  q.key = (k, opts) => {
    const o = Object.assign({ key: k, bubbles: true, cancelable: true }, opts || {});
    const n = getSelection().anchorNode || d;
    const target = n.nodeType === 3 ? n.parentNode : n;
    const ev = new KeyboardEvent('keydown', o);
    (target || d).dispatchEvent(ev);
    return ev.defaultPrevented;
  };
  q.type = str => {
    for (const ch of str) if (!q.key(ch)) document.execCommand('insertText', false, ch);
  };
  q.enter = shift => {
    if (!q.key('Enter', { shiftKey: !!shift }))
      document.execCommand(shift ? 'insertLineBreak' : 'insertParagraph');
  };
  q.pasteEvent = (plain, html) => {
    const dt = new DataTransfer();
    dt.setData('text/plain', plain);
    if (html) dt.setData('text/html', html);
    d.dispatchEvent(new ClipboardEvent('paste', { clipboardData: dt, bubbles: true, cancelable: true }));
  };
  q.html = () => d.innerHTML;
  q.md = () => docToMarkdown();

  const R = [];
  const T = (name, cond, extra) => R.push({ name, pass: !!cond, extra: extra === undefined ? null : extra });
  const md = () => q.md(), html = () => q.html();

  /* ---- 1. Enter / Shift+Enter ---- */
  q.reset('First line'); q.caretLast(); q.enter(false);
  T('Enter: exactly two paragraphs', d.querySelectorAll('p').length === 2, html());
  T('Enter: no stray <div> or <br>', !/<div|<br/i.test(html()), html());
  T('Enter: markdown stable', md() === 'First line\n', JSON.stringify(md()));

  q.reset('abcdef'); q.setCaret(q.textNodes()[0], 3); q.enter(true);
  T('Shift+Enter: exactly one hard <br>', (html().match(/<br class="hard"/g) || []).length === 1, html());
  T('Shift+Enter: visible marker', /class="hardbreak"/.test(html()), html());
  T('Shift+Enter: no doubled <br>', (html().match(/<br/g) || []).length === 1, html());
  T('Shift+Enter: serializes as two spaces', md() === 'abc  \ndef\n', JSON.stringify(md()));
  const hbRt = mdToHtml(md());
  T('Shift+Enter: round-trips', /<br class="hard"/.test(hbRt) && /class="hardbreak"/.test(hbRt), hbRt);

  q.reset('abcdef'); q.setCaret(q.textNodes()[0], 3); q.enter(false);
  T('Enter mid-line: two paragraphs', html() === '<p>abc</p><p>def</p>', html());
  T('Enter mid-line: blank line in md', md() === 'abc\n\ndef\n', JSON.stringify(md()));

  q.reset('x'); q.caretLast(); q.enter(false); q.enter(false); q.enter(false);
  T('3x Enter: 4 paragraphs, zero <br>', d.querySelectorAll('p').length === 4 && !/<br/.test(html()), html());

  q.reset('abcdef'); q.setCaret(q.textNodes()[0], 3); q.enter(true); q.key('Backspace');
  T('Backspace removes the hard break in one press', html() === '<p>abcdef</p>', html());

  /* ---- 2. Paste idempotence ---- */
  q.reset('- one\n- two\n- three\n'); q.caretLast();
  for (let i = 1; i <= 3; i++) {
    applyPaste('one\ntwo\nthree');
    const m = md(), lines = m.trim().split('\n');
    T('paste #' + i + ': no blank lines', !m.includes('\n\n'), JSON.stringify(m));
    T('paste #' + i + ': all lines are list items', lines.every(l => /^- \S+$/.test(l)), JSON.stringify(lines));
    T('paste #' + i + ': grows by exactly 3', lines.length === 3 + 3 * i, lines.length);
  }
  q.reset('- a\n'); q.caretLast();
  q.pasteEvent('b\nc', '<ul><li>b</li><li>c</li></ul>');
  T('rich HTML paste preserves list items', md() === '- a\n- b\n- c\n', JSON.stringify(md()));
  q.reset('Intro\n'); q.caretLast();
  applyPaste('## Heading\n\n- x\n- y\n');
  T('markdown paste creates heading + list',
    /<h2>/.test(html()) && /<ul>/.test(html()) && !md().includes('\n\n\n'), html());
  q.reset('A\n'); q.caretLast(); applyPaste('one\ntwo');
  T('plain multiline paste makes one <br>',
    (html().match(/<br/g) || []).length === 1 && !/<br class="hard"/.test(html()), html());

  /* ---- 4. Heading / quote input rules ---- */
  q.reset(''); q.type('## '); T('## -> <h2>', /<h2>/.test(html()), html());
  q.type('Title'); T('heading serializes to ##', md() === '## Title\n', JSON.stringify(md()));
  q.reset(''); q.type('> '); q.type('Quote');
  T('> -> <blockquote>', /<blockquote>/.test(html()) && md() === '> Quote\n', html());
  q.reset(''); q.type('- [ ] '); q.type('todo');
  T('task input rule still works',
    /<li class="task"><input type="checkbox">/.test(html()) && md() === '- [ ] todo\n', html());

  /* ---- 5. Ordered list starts + restarts ---- */
  q.reset(''); q.type('1. ');
  T('1. creates <ol start="1">', /<ol start="1">/.test(html()), html());
  T('empty li is non-empty so marker paints', (d.querySelector('li').textContent || '').length > 0, html());
  T('empty list serializes to a spec-valid "1. "', md() === '1. \n', JSON.stringify(md()));
  q.type('hello'); q.enter(false); q.type('world'); q.enter(false); q.enter(false);
  q.type('1. '); q.type('second');
  T('second ordered list stays separate', d.querySelectorAll('ol').length === 2, html());
  T('second list keeps its own 1.',
    md().includes('1. second') && !md().includes('3. second'), JSON.stringify(md()));
  const olRt = mdToHtml(md());
  T('restart survives render round-trip', (olRt.match(/<ol/g) || []).length === 2, olRt);

  /* ---- 3. Unsaved-changes guard (browser side) ---- */
  q.reset('x'); clearTimeout(saveTimer);
  T('clean document: no unsaved flag', window.__hasUnsavedChanges() === false);
  markChanged(); clearTimeout(saveTimer);
  T('dirty document: unsaved flag set', window.__hasUnsavedChanges() === true);

  /* ---- 6. New bullet list BELOW an existing list (1.10.1 regression) ----
     Repro: type "- ", items, Enter on the empty item to leave the list, then
     "* " below it. The new list used to be merged into the one above, which
     moved the live <li> and dropped the caret at the document start. */
  q.reset(''); q.type('- '); q.type('one'); q.enter(false);
  q.type('two'); q.enter(false); q.enter(false);
  T('exit on empty bullet lands in a left-margin paragraph',
    d.querySelectorAll('p').length === 1 && d.querySelectorAll('ul').length === 1, html());
  q.type('* ');
  T('new list below stays a separate list', d.querySelectorAll('ul').length === 2, html());
  const sel = getSelection(), second = d.querySelectorAll('ul')[1].querySelector('li');
  T('caret stays inside the NEW list item',
    sel.anchorNode && closestTag(sel.anchorNode, 'LI') === second, html());
  T('caret is not at the document start',
    !(sel.anchorNode && sel.anchorNode.nodeType === 1 && sel.anchorNode === d), html());
  q.type('three');
  T('typing lands in the new list', md().includes('* three'), JSON.stringify(md()));
  const savedMd = md(), ulRt = mdToHtml(savedMd);
  T('two bullet lists survive a render round-trip',
    (ulRt.match(/<ul/g) || []).length === 2, ulRt);
  q.reset(savedMd);
  T('two bullet lists survive save/reload', d.querySelectorAll('ul').length === 2, html());
  T('saved markdown is byte-stable across reload', md() === savedMd, JSON.stringify(md()));
  q.reset(''); q.type('- '); q.type('only');
  T('a lone typed list keeps plain - bullets', md() === '- only\n', JSON.stringify(md()));

  /* The restarted list may be empty (the user has not typed into it yet).
     A bare marker must still reload as a list, not a paragraph of text. */
  q.reset(''); q.type('- '); q.type('one'); q.enter(false); q.enter(false);
  q.type('* ');
  const emptyMd = md();
  T('empty restarted list stays two lists on render',
    (mdToHtml(emptyMd).match(/<ul/g) || []).length === 2, JSON.stringify(emptyMd));
  q.reset(emptyMd);
  T('empty restarted list reloads as two lists',
    d.querySelectorAll('ul').length === 2, html());
  T('empty restarted list markdown is byte-stable', md() === emptyMd, JSON.stringify(md()));

  /* ---- 7. Adjacent lists flush + bullet always painted (1.10.2) ---- */
  q.reset(''); q.type('- '); q.type('aaa'); q.enter(false); q.type('bbb');
  q.enter(false); q.enter(false); q.type('* '); q.type('ccc');
  const ua = d.querySelectorAll('ul');
  const gapPx = +(ua[1].getBoundingClientRect().top - ua[0].getBoundingClientRect().bottom).toFixed(1);
  T('adjacent lists have zero phantom gap', Math.abs(gapPx) < 1, gapPx);
  T('no stray whitespace text nodes between blocks',
    [...d.childNodes].filter(n => n.nodeType === 3).length === 0, html());
  const savedMd7 = md(); q.reset(savedMd7);
  const ub = d.querySelectorAll('ul');
  T('gap stays zero after save/reload',
    Math.abs(ub[1].getBoundingClientRect().top - ub[0].getBoundingClientRect().bottom) < 1, html());
  T('no stray text nodes after reload',
    [...d.childNodes].filter(n => n.nodeType === 3).length === 0, html());
  q.reset(''); q.type('* ');
  const fresh = d.querySelector('li');
  T('fresh bullet uses a non-breaking placeholder',
    fresh && fresh.firstChild && fresh.firstChild.nodeValue.charCodeAt(0) === 160, html());
  T('fresh bullet li has a line box',
    fresh && parseFloat(getComputedStyle(fresh).minHeight) > 0, html());
  q.type('hello');
  T('typing after the placeholder serializes cleanly', md() === '- hello\n', JSON.stringify(md()));
  T('empty list renders with a placeholder too',
    /<li>&nbsp;<\/li>/.test(mdToHtml('-\n')), mdToHtml('-\n'));

  /* ---- 8. CommonMark block invariants (1.10.3) ----
     A heading is a BLOCK. Markdown can never put an H2 on the same line as
     regular paragraph text, so the live DOM must never contain one. */
  const nest = (tag, before) => {
    q.reset('');
    const p = document.createElement('p');
    p.appendChild(document.createTextNode(before));
    const inner = document.createElement(tag);
    inner.appendChild(document.createTextNode('something'));
    p.appendChild(inner); d.appendChild(p); clearTimeout(saveTimer);
    return p;
  };
  nest('h2', 'Dkljhefdlkfjlkfjc ');
  T('nested block is detected', hasNestedBlock(), html());
  d.dispatchEvent(new InputEvent('input', { bubbles: true }));
  T('input event repairs the nested block', !hasNestedBlock(), html());
  T('repaired doc has no inline heading', !/<h2/.test(html()), html());
  T('repaired doc is valid Markdown', md() === 'Dkljhefdlkfjlkfjc something\n', JSON.stringify(md()));
  nest('ul', 'head');
  T('list nested in a heading is detected', hasNestedBlock(), html());
  sanitizeBlockStructure();
  T('repair leaves a structure Markdown can express', !hasNestedBlock(), html());
  // formatBlock converts WHOLE top-level blocks, never a partial selection.
  q.reset('alpha beta\n');
  const nm = q.textNodes()[0], kk = nm.nodeValue.indexOf('beta');
  const rr = document.createRange(); rr.setStart(nm, kk); rr.setEnd(nm, kk + 4);
  const ss = getSelection(); ss.removeAllRanges(); ss.addRange(rr);
  formatBlock('h2');
  T('formatBlock converts the whole block', html() === '<h2>alpha beta</h2>', html());
  T('formatBlock never nests a block', !hasNestedBlock(), html());
  // A heading always stays its own block; text never joins its line.
  q.reset('## Heading\n\nplain text\n');
  T('heading and paragraph are separate blocks',
    html() === '<h2>Heading</h2><p>plain text</p>', html());
  T('heading + paragraph round-trip is byte-stable', md() === '## Heading\n\nplain text\n', JSON.stringify(md()));
  // Empty list items are written as valid CommonMark, never a bare marker.
  q.reset(''); q.type('* ');
  T('empty list item saves with a space after the marker', md() === '- \n', JSON.stringify(md()));
  q.reset('1. \n');
  T('spec-valid empty ordered list is preserved', md() === '1. \n', JSON.stringify(md()));
  // WebKit can also FAKE a heading with an inline span carrying heading
  // styles. It has no Markdown meaning and must not survive in the editor.
  q.reset('Dkljhefdlkfjlkfjc something\n');
  const pn = d.querySelector('p'); pn.firstChild.nodeValue = 'Dkljhefdlkfjlkfjc ';
  const fake = document.createElement('span');
  fake.style.cssText = 'font-size:21px;font-weight:700';
  fake.textContent = 'something'; pn.appendChild(fake);
  clearTimeout(saveTimer);
  T('inline fake heading is detected', hasForeignStructure(), html());
  d.dispatchEvent(new InputEvent('input', { bubbles: true }));
  T('inline fake heading is removed', !hasForeignStructure() && !/<span style/.test(html()), html());
  T('fake heading saves as plain text', md() === 'Dkljhefdlkfjlkfjc something\n', JSON.stringify(md()));

  const failed = R.filter(r => !r.pass);
  return { total: R.length, passed: R.length - failed.length, failed: failed.length, results: R };
})()
