# /// script
# requires-python = ">=3.9"
# ///
"""Connects a USB phone to test servers on this Mac's loopback. The other half is UITests/HostTunnel.swift.

usbmuxd only opens connections towards the phone. Spare connections wait on the phone's control port;
the first two bytes that arrive on one name the Mac port to join it to.
"""

import os
import plistlib
import socket
import struct
import sys
import threading
import time

SPARES = 8


def exactly(sock, count):
    data = b""
    while len(data) < count:
        block = sock.recv(count - len(data))
        if not block:
            raise ConnectionError("closed")
        data += block
    return data


def ask(sock, **message):
    body = plistlib.dumps(dict(message, ClientVersionString="uitest", ProgName="uitest"))
    sock.sendall(struct.pack("<IIII", 16 + len(body), 1, 8, 1) + body)
    size = struct.unpack("<IIII", exactly(sock, 16))[0]
    return plistlib.loads(exactly(sock, size - 16))


def dial(mux, udid, port):
    with_device = socket.socket(socket.AF_UNIX)
    try:
        with_device.connect(mux)
        for entry in ask(with_device, MessageType="ListDevices")["DeviceList"]:
            info = entry["Properties"]
            if info["ConnectionType"] == "USB" and info["SerialNumber"].replace("-", "") == udid.replace("-", ""):
                break
        else:
            raise ConnectionError("phone not on USB")
        reply = ask(
            with_device, MessageType="Connect", DeviceID=entry["DeviceID"], PortNumber=socket.htons(port)
        )
        if reply["Number"] != 0:
            raise ConnectionError(f"usbmuxd result {reply['Number']}")
        return with_device
    except BaseException:
        with_device.close()
        raise


def copy(source, sink):
    try:
        while block := source.recv(65536):
            sink.sendall(block)
        sink.shutdown(socket.SHUT_WR)
    except OSError:
        for end in (source, sink):
            try:
                end.shutdown(socket.SHUT_RDWR)
            except OSError:
                continue


def join(phone, port):
    with phone, socket.create_connection(("127.0.0.1", port)) as server:
        back = threading.Thread(target=copy, args=(server, phone), daemon=True)
        back.start()
        copy(phone, server)
        back.join()


def spare(mux, udid, control, ports):
    while True:
        try:
            phone = dial(mux, udid, control)
        except OSError:
            time.sleep(0.2)
            continue
        try:
            port = struct.unpack(">H", exactly(phone, 2))[0]
        except OSError:
            phone.close()
            continue
        if port in ports:
            threading.Thread(target=join, args=(phone, port), daemon=True).start()
        else:
            phone.close()


if __name__ == "__main__":
    udid, control, *ports = sys.argv[1:]
    mux = os.environ.get("USBMUXD_SOCKET", "/var/run/usbmuxd")
    workers = [
        threading.Thread(target=spare, args=(mux, udid, int(control), set(map(int, ports))), daemon=True)
        for _ in range(SPARES)
    ]
    for worker in workers:
        worker.start()
    for worker in workers:
        worker.join()
