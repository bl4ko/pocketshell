# /// script
# requires-python = ">=3.9"
# ///
"""uitest-files.py PORT TMP RUN_DIR

Gives the UI tests the files that the test sshd's shells and uploads leave on this Mac:
`psh-*` in TMP and everything in RUN_DIR.
"""

import json
import os
import shutil
import struct
import sys
import zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

KEY = os.environ["PS_TEST_FILES_KEY"]
TMP, RUN = (Path(p).resolve() for p in sys.argv[2:4])


def allowed(path):
    if path.is_relative_to(RUN):
        return path != RUN
    return path.is_relative_to(TMP) and path != TMP and path.relative_to(TMP).parts[0].startswith("psh-")


def listing(root):
    if root == TMP:
        return [p.name for p in TMP.glob("psh-*")]
    return [str(p.relative_to(root)) for p in root.rglob("*") if p.is_file()]


def png(color, size=300):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    rows = (b"\0" + bytes(color) * size) * size
    header = struct.pack(">IIBBBBB", size, size, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b"")


PHOTOS = {"/photo/orange.png": png((255, 140, 0)), "/photo/blue.png": png((0, 90, 255))}


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def answer(self, status, body=b"", kind="application/octet-stream"):
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def target(self):
        if self.headers.get("Authorization") != f"Bearer {KEY}":
            self.answer(401)
            return None, None
        url = urlsplit(self.path)
        path = Path(parse_qs(url.query).get("path", [""])[0]).resolve()
        action = url.path.strip("/")
        if not allowed(path) and not (action == "list" and path == TMP):
            self.answer(403)
            return None, None
        return action, path

    def do_GET(self):
        # Safari saves these to an empty photo library; it cannot send the key.
        if self.path in PHOTOS:
            self.answer(200, PHOTOS[self.path], "image/png")
            return
        action, path = self.target()
        if action == "list" and path.is_dir():
            self.answer(200, json.dumps(listing(path)).encode())
        elif action == "file" and path.is_file():
            self.answer(200, path.read_bytes())
        elif action:
            self.answer(404)

    def do_DELETE(self):
        action, path = self.target()
        if not action:
            return
        if action != "file":
            self.answer(404)
            return
        if path.is_dir():
            shutil.rmtree(path)
        else:
            path.unlink(missing_ok=True)
        self.answer(200)


if __name__ == "__main__":
    ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Handler).serve_forever()
