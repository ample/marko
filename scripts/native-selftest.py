#!/usr/bin/env python3
"""Run the built Marko.app with --selftest and assert the diagnostic log.

The browser harness (scripts/editing-qa.js) covers DOM behaviour in Chrome;
this covers the code paths that only exist in the native AppKit shell: the
Cmd+Q / window-close unsaved-changes guard, the HTML pasteboard flavor, and
the same editing rules inside the WKWebView that actually ships in the app.
Requires an interactive macOS GUI session (a WindowServer); it is a local
verifier, not a CI gate.

Usage: python3 scripts/native-selftest.py   (exit 0 = pass)
"""
import os
import re
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APP = ROOT / 'Marko.app' / 'Contents' / 'MacOS' / 'Marko'
LOG = Path('/tmp/marko-debug.log')

if not APP.exists():
    sys.exit(f'BLOCKED: built app missing at {APP} (run ./build.sh first)')

# Diagnostics are opt-in; start from a clean log so every assertion below is
# about THIS run, not a previous one.
LOG.write_text('', encoding='utf-8')
env = dict(os.environ, MARKO_DEBUG='1')
proc = subprocess.Popen([str(APP), '--selftest'], env=env,
                        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
try:
    time.sleep(10)
finally:
    proc.terminate()
    try:
        proc.wait(timeout=3)
    except subprocess.TimeoutExpired:
        proc.kill()

text = LOG.read_text(encoding='utf-8', errors='replace') if LOG.exists() else ''
print(f'log lines: {len(text.splitlines())}')
for line in text.splitlines():
    if 'SELFTEST QUITGUARD' in line or 'SELFTEST EDIT' in line or 'CLOSE SAVE' in line:
        print('  ' + line.split(': ', 1)[-1])

def dirty_ok(line):
    m = re.search(r'dirty=(\d+)', line)
    return m is not None and int(m.group(1)) >= 1


checks = []
quit_line = next((l for l in text.splitlines() if 'SELFTEST QUITGUARD' in l), '')
edit_line = next((l for l in text.splitlines() if 'SELFTEST EDIT' in l), '')

# Swift interpolates Bool as "true"/"false" (lowercase).
for label, cond in [
    ('quit guard ran', bool(quit_line)),
    ('dirty window detected', dirty_ok(quit_line)),
    ('Cmd+Q cancel returns terminateCancel', 'quitCancel=true' in quit_line),
    ('close cancel keeps the window open', 'closeCancelKeepsOpen=true' in quit_line),
    ('close discard allows the close', 'closeDiscardCloses=true' in quit_line),
    ('save/discard decisions map correctly',
        'saveChoice=true' in quit_line and 'discardChoice=true' in quit_line),
    ('editing rules ran in WKWebView', bool(edit_line)),
    ('## input rule works in WKWebView', 'heading=true/true' in edit_line),
    ('Enter splits deterministically', 'enter="<p>abc</p><p></p>"' in edit_line),
    ('Shift+Enter is a hard break', 'hard=true' in edit_line),
    ('repeated paste adds no blank lines', 'pasteNoBlank=true' in edit_line),
    ('ordered-list restart survives render', 'restart=2' in edit_line),
    ('new list below stays separate and keeps the caret',
        'listBelow=2/caretInNew' in edit_line),
    ('list-below break survives a render round trip',
        'listBelowRT=2' in edit_line),
    ('adjacent lists have no phantom gap in WKWebView', 'listGap=0' in edit_line),
    ('fresh list item uses a non-breaking placeholder in WKWebView',
        'freshLi=160/' in edit_line and 'minH=na' not in edit_line),
    ('WKWebView marker snapshot captured', 'SNAPSHOT ok' in text),
    ('every native editing operation ends Markdown-representable',
        'badOps=none' in edit_line),
]:
    checks.append((label, bool(cond)))

jserrs = [l for l in text.splitlines() if 'JSERROR' in l]
print(f'JS errors in log: {len(jserrs)}')
for e in jserrs[:5]:
    print('  ' + e.split(': ', 1)[-1])

failed = 0
for label, ok in checks:
    print(('  PASS  ' if ok else '  FAIL  ') + label)
    if not ok:
        failed += 1
print(f'\n{len(checks) - failed}/{len(checks)} native selftest checks passed')
sys.exit(1 if failed else 0)
