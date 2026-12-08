/* Browser-side QA harness for Marko's editing experience.
 *
 * Load index.html in a real browser (file:// is fine) and evaluate this whole
 * file in the page. It simulates real keystrokes (KeyboardEvent + execCommand,
 * honouring defaultPrevented) and asserts the rendered DOM and the serialized
 * Markdown. Exit is the returned object, not a shell code — CI uses the pure
 * vm verifier verify-editing.mjs; this harness covers DOM-dependent behaviour.
 *
 * Covers the five editing complaints that motivated the 1.10.0 pass:
 *   1. Enter vs Shift+Enter determinism + visible hard breaks
 *   2. copy/paste of list items never accumulates whitespace
 *   3. unsaved-changes guard (browser side; native side is --selftest)
 *   4. ## / > input rules
 *   5. "1." list markers and a second ordered list below an existing one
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
  T('empty list serializes to 1.', md() === '1.\n', JSON.stringify(md()));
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

  const failed = R.filter(r => !r.pass);
  return { total: R.length, passed: R.length - failed.length, failed: failed.length, results: R };
})()
