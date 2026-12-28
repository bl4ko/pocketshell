"""uitest-servers-test.py FILES_PORT ECHO_PORT: the file server and the USB tunnel, against a fake usbmuxd."""

import json
import os
import plistlib
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
FILES_PORT, ECHO_PORT = map(int, sys.argv[1:3])
CONTROL_PORT = 40123
UDID = "00001111-AAAA"


def stop(process):
    process.terminate()
    process.wait(timeout=5)


class FilesTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.tmp, self.run_dir = Path(folder.name) / "tmp", Path(folder.name) / "run"
        self.tmp.mkdir()
        self.run_dir.mkdir()
        server = subprocess.Popen(
            [sys.executable, "-I", str(HERE / "uitest-files.py"), str(FILES_PORT), str(self.tmp), str(self.run_dir)],
            env=dict(os.environ, PS_TEST_FILES_KEY="key"),
        )
        self.addCleanup(stop, server)
        for _ in range(100):
            try:
                socket.create_connection(("127.0.0.1", FILES_PORT)).close()
                break
            except OSError:
                time.sleep(0.05)

    def call(self, action, path, method="GET", key="key"):
        url = f"http://127.0.0.1:{FILES_PORT}/{action}?" + urllib.parse.urlencode({"path": str(path)})
        request = urllib.request.Request(url, method=method, headers={"Authorization": f"Bearer {key}"})
        try:
            with urllib.request.urlopen(request, timeout=5) as reply:
                return reply.status, reply.read()
        except urllib.error.HTTPError as error:
            error.close()
            return error.code, b""

    def test_only_test_files_with_the_key(self):
        upload, other = self.tmp / "psh-upload.jpg", self.tmp / "other"
        self.assertEqual(self.call("file", upload)[0], 404)
        upload.write_bytes(b"\x00\xff")
        other.write_text("private")
        log = self.run_dir / "logs" / "day" / "one.jsonl"
        log.parent.mkdir(parents=True)
        log.write_text("line")
        self.assertEqual(self.call("file", upload), (200, b"\x00\xff"))
        self.assertEqual(json.loads(self.call("list", self.tmp)[1]), ["psh-upload.jpg"])
        self.assertEqual(json.loads(self.call("list", self.run_dir / "logs")[1]), ["day/one.jsonl"])
        self.assertEqual(self.call("file", upload, key="wrong")[0], 401)
        for method in ("GET", "DELETE"):
            for path in ("/etc/passwd", self.tmp, self.run_dir, other, f"{upload}/../other", f"{self.run_dir}/../tmp/other"):
                with self.subTest(path=path, method=method):
                    self.assertEqual(self.call("file", path, method)[0], 403)
        self.assertEqual(self.call("list", self.tmp, "DELETE")[0], 404)
        self.assertTrue(upload.exists())
        self.assertEqual(self.call("file", upload, "DELETE")[0], 200)
        self.assertFalse(upload.exists())
        self.assertTrue(other.exists())


class TunnelTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.mux = socket.socket(socket.AF_UNIX)
        self.addCleanup(self.mux.close)
        self.mux.bind(folder.name + "/mux")
        self.mux.listen(32)
        self.mux.settimeout(10)
        self.echo = socket.create_server(("127.0.0.1", ECHO_PORT))
        self.addCleanup(self.echo.close)
        threading.Thread(target=self.serve_echo, daemon=True).start()
        tunnel = subprocess.Popen(
            [sys.executable, "-I", str(HERE / "uitest-tunnel.py"), UDID, str(CONTROL_PORT), str(ECHO_PORT)],
            env=dict(os.environ, USBMUXD_SOCKET=folder.name + "/mux"),
        )
        self.addCleanup(stop, tunnel)

    def serve_echo(self):
        while True:
            try:
                client, _ = self.echo.accept()
            except OSError:
                return
            with client:
                while data := client.recv(65536):
                    client.sendall(data)

    def phone(self, connect_result=0):
        """The phone's end of the next connection that the tunnel opens."""
        link, _ = self.mux.accept()
        link.settimeout(10)
        for reply in (
            {
                "DeviceList": [
                    {"DeviceID": 3, "Properties": {"ConnectionType": "Network", "SerialNumber": UDID}},
                    {"DeviceID": 7, "Properties": {"ConnectionType": "USB", "SerialNumber": UDID.replace("-", "")}},
                ]
            },
            {"Number": connect_result},
        ):
            size = struct.unpack("<IIII", link.recv(16, socket.MSG_WAITALL))[0]
            request = plistlib.loads(link.recv(size - 16, socket.MSG_WAITALL))
            if request["MessageType"] == "Connect":
                self.assertEqual((request["DeviceID"], request["PortNumber"]), (7, socket.htons(CONTROL_PORT)))
            body = plistlib.dumps(reply)
            link.sendall(struct.pack("<IIII", 16 + len(body), 1, 8, 1) + body)
        return link

    def test_joins_app_connections_to_the_named_mac_port(self):
        self.phone(connect_result=3).close()
        payload = os.urandom(300_000)
        with self.phone() as first, self.phone() as second:
            for link in (second, first):
                link.sendall(struct.pack(">H", ECHO_PORT))
                threading.Thread(target=link.sendall, args=(payload,), daemon=True).start()
                self.assertEqual(link.recv(len(payload), socket.MSG_WAITALL), payload)
                link.shutdown(socket.SHUT_WR)
                self.assertEqual(link.recv(1), b"")

    def test_refuses_other_mac_ports(self):
        with self.phone() as link:
            link.sendall(struct.pack(">H", 22))
            self.assertEqual(link.recv(1), b"")


if __name__ == "__main__":
    unittest.main(argv=sys.argv[:1])
