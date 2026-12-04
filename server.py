#!/usr/bin/env python3
"""markdown-editor — local single-pane .md reader/editor.

Stdlib only. Reads/writes real files under ~/Workspace with atomic writes,
optimistic concurrency (mtime), a revision-history slot, and a jail. The UI is
served from index.html with a per-installation pairing token injected.
"""
import hashlib
import json
import os
import secrets
import tempfile
import urllib.parse
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ROOT = os.path.realpath(os.path.expanduser("~/Workspace"))
HERE = os.path.dirname(os.path.abspath(__file__))
PORT = int(os.environ.get("MD_PORT", "8420"))
BIND = os.environ.get("MD_BIND", "127.0.0.1")
MAX_BYTES = 2 * 1024 * 1024
EXTS = (".md", ".markdown")
TOKEN_FILE = os.path.join(HERE, ".token")
HISTORY = os.path.join(HERE, "history")
MAX_REVISIONS = 20
INDEX = os.path.join(HERE, "index.html")


def get_token():
    if not os.path.exists(TOKEN_FILE):
        with open(TOKEN_FILE, "w") as f:
            f.write(secrets.token_urlsafe(24))
        os.chmod(TOKEN_FILE, 0o600)
    with open(TOKEN_FILE) as f:
        return f.read().strip()


TOKEN = get_token()


class HttpError(Exception):
    def __init__(self, status, message):
        super().__init__(str(message))
        self.status = status
        self.message = message


def resolve(rel):
    if not rel or "\x00" in rel:
        raise HttpError(400, "empty or invalid path")
    target = os.path.realpath(os.path.join(ROOT, rel.lstrip("/")))
    if target != ROOT and not target.startswith(ROOT + os.sep):
        raise HttpError(403, "path escapes workspace")
    if not target.endswith(EXTS):
        raise HttpError(403, "only .md / .markdown files")
    if os.path.islink(target):
        raise HttpError(403, "symlinks are refused")
    return target


def history_slot(path):
    return os.path.join(HISTORY, hashlib.sha256(path.encode()).hexdigest()[:16])


def keep_revision(path):
    try:
        slot = history_slot(path)
        os.makedirs(slot, exist_ok=True)
        ts = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S.%fZ")
        with open(path, "rb") as src, open(os.path.join(slot, ts + ".md"), "wb") as dst:
            dst.write(src.read())
        revs = sorted(os.listdir(slot))
        for old in revs[:-MAX_REVISIONS]:
            os.remove(os.path.join(slot, old))
    except OSError:
        pass  # history must never break a write


def read_doc(rel):
    path = resolve(rel)
    if not os.path.isfile(path):
        raise HttpError(404, "not found: " + rel)
    st = os.stat(path)
    if st.st_size > MAX_BYTES:
        raise HttpError(413, "file over 2 MB")
    with open(path, "rb") as f:
        data = f.read()
    return {"path": rel, "content": data.decode("utf-8", errors="replace"),
            "mtime": st.st_mtime, "size": st.st_size}


def write_doc(rel, content, base_mtime):
    path = resolve(rel)
    data = content.encode("utf-8")
    if len(data) > MAX_BYTES:
        raise HttpError(413, "content over 2 MB")
    if os.path.exists(path):
        st = os.stat(path)
        if base_mtime is not None and abs(st.st_mtime - float(base_mtime)) > 1e-6:
            with open(path, "rb") as f:
                theirs = f.read().decode("utf-8", errors="replace")
            raise HttpError(409, {"error": "changed on disk",
                                 "content": theirs, "mtime": st.st_mtime})
        keep_revision(path)
    d = os.path.dirname(path)
    os.makedirs(d, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=d, prefix=".mde-", suffix=".tmp")
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
        os.replace(tmp, path)
    except BaseException:
        try:
            os.remove(tmp)
        except OSError:
            pass
        raise
    return {"path": rel, "mtime": os.stat(path).st_mtime}


def create_doc(rel):
    path = resolve(rel)
    if os.path.exists(path):
        raise HttpError(409, "already exists")
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "xb") as f:
        f.write(b"")
    return {"path": rel, "mtime": os.stat(path).st_mtime}


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "markdown-editor 1.0"

    def log_message(self, fmt, *args):
        pass

    def send_json(self, obj, status=200):
        body = json.dumps(obj).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def authed(self):
        return secrets.compare_digest(self.headers.get("Authorization", ""),
                                      "Bearer " + TOKEN)

    def body(self):
        n = int(self.headers.get("Content-Length", "0") or 0)
        if n > MAX_BYTES * 2:
            raise HttpError(413, "body too large")
        raw = self.rfile.read(n) if n else b"{}"
        try:
            return json.loads(raw.decode("utf-8"))
        except (ValueError, UnicodeDecodeError):
            raise HttpError(400, "invalid JSON")

    def handle_one_request(self):
        try:
            super().handle_one_request()
        except HttpError as e:
            self.send_json(e.message if isinstance(e.message, (dict, str)) else {"error": str(e.message)},
                           e.status)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def do_GET(self):
        p = urllib.parse.urlparse(self.path)
        if p.path in ("/", "/index.html"):
            try:
                with open(INDEX, encoding="utf-8") as f:
                    body = f.read().replace("__TOKEN__", TOKEN).encode()
            except OSError:
                body = b"<h1>index.html missing</h1>"
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)
            return
        if not self.authed():
            return self.send_json({"error": "unauthorized"}, 401)
        q = urllib.parse.parse_qs(p.query)
        if p.path == "/api/health":
            return self.send_json({"ok": True, "root": ROOT})
        if p.path == "/api/file":
            return self.send_json(read_doc(q.get("path", [""])[0]))
        return self.send_json({"error": "not found"}, 404)

    def do_PUT(self):
        if not self.authed():
            return self.send_json({"error": "unauthorized"}, 401)
        b = self.body()
        return self.send_json(write_doc(b.get("path", ""), b.get("content", ""),
                                        b.get("base_mtime")))

    def do_POST(self):
        if not self.authed():
            return self.send_json({"error": "unauthorized"}, 401)
        b = self.body()
        return self.send_json(create_doc(b.get("path", "")))


if __name__ == "__main__":
    srv = ThreadingHTTPServer((BIND, PORT), Handler)
    srv.daemon_threads = True
    print(f"markdown-editor serving {ROOT} on http://{BIND}:{PORT}/", flush=True)
    srv.serve_forever()
