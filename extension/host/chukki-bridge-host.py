#!/usr/bin/env python3
"""Native messaging relay between Chrome stdio (uint32-LE length prefix) and Chukki's Unix socket."""
import os
import select
import socket
import struct
import sys

SOCKET_PATH = os.path.expanduser("~/Library/Application Support/Chukki/bridge.sock")
MAX_BYTES = 2_000_000


def read_exact(fd, count):
    buf = bytearray()
    while len(buf) < count:
        chunk = os.read(fd, count - len(buf))
        if not chunk:
            return None
        buf.extend(chunk)
    return bytes(buf)


def read_frame(fd):
    header = read_exact(fd, 4)
    if header is None:
        return None
    (size,) = struct.unpack("<I", header)
    if size == 0 or size > MAX_BYTES:
        return None
    return read_exact(fd, size)


def write_frame(fd, payload):
    frame = struct.pack("<I", len(payload)) + payload
    view = memoryview(frame)
    while view:
        written = os.write(fd, view)
        view = view[written:]


def main():
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    sock.connect(SOCKET_PATH)
    sfd = sock.fileno()
    in_fd = sys.stdin.fileno()
    out_fd = sys.stdout.fileno()
    try:
        while True:
            readable, _, _ = select.select([in_fd, sfd], [], [])
            if in_fd in readable:
                payload = read_frame(in_fd)
                if payload is None:
                    break
                write_frame(sfd, payload)
            if sfd in readable:
                payload = read_frame(sfd)
                if payload is None:
                    break
                write_frame(out_fd, payload)
    finally:
        sock.close()


if __name__ == "__main__":
    main()
