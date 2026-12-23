#!/usr/bin/env python3
"""Native messaging relay between Chrome stdio (uint32-LE length prefix) and Chukki's Unix socket."""
import json
import os
import select
import socket
import stat
import struct
import sys

SOCKET_PATH = os.path.expanduser("~/Library/Application Support/Chukki/bridge.sock")
TOKEN_PATH = os.path.expanduser("~/Library/Application Support/Chukki/bridge.token")
MAX_BYTES = 2_000_000
MAX_CHROME_OUT_BYTES = 1_048_576  # Chrome rejects host->extension native messages above 1 MiB.


def is_owner_only(path, kind_check):
    try:
        st = os.lstat(path)
    except OSError:
        return False
    return (
        kind_check(st.st_mode)
        and st.st_uid == os.getuid()
        and (st.st_mode & 0o077) == 0
    )


def read_exact(fd, count):
    buf = bytearray()
    while len(buf) < count:
        chunk = os.read(fd, count - len(buf))
        if not chunk:
            return None
        buf.extend(chunk)
    return bytes(buf)


def read_frame(fd, max_bytes=MAX_BYTES):
    header = read_exact(fd, 4)
    if header is None:
        return None
    (size,) = struct.unpack("<I", header)
    if size == 0 or size > max_bytes:
        return None
    return read_exact(fd, size)


def write_frame(fd, payload):
    frame = struct.pack("<I", len(payload)) + payload
    view = memoryview(frame)
    while view:
        written = os.write(fd, view)
        if written <= 0:
            raise BrokenPipeError("short write")
        view = view[written:]


def read_token():
    if not is_owner_only(TOKEN_PATH, stat.S_ISREG):
        return ""
    try:
        flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)
        fd = os.open(TOKEN_PATH, flags)
        try:
            fh = os.fdopen(fd, "r", encoding="utf-8")
        except Exception:
            os.close(fd)
            raise
        with fh:
            token = fh.read(512).strip()
            return token if 0 < len(token) <= 256 else ""
    except OSError:
        return ""


def attach_token(payload):
    try:
        msg = json.loads(payload.decode("utf-8"))
    except (ValueError, UnicodeDecodeError):
        return payload
    if isinstance(msg, dict) and msg.get("type") == "hello":
        token = read_token()
        if token:
            msg["token"] = token
        else:
            msg.pop("token", None)
        return json.dumps(msg, separators=(",", ":")).encode("utf-8")
    return payload


def main():
    if not is_owner_only(SOCKET_PATH, stat.S_ISSOCK):
        return 1
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    try:
        sock.connect(SOCKET_PATH)
    except OSError:
        sock.close()
        return 1
    sfd = sock.fileno()
    in_fd = sys.stdin.fileno()
    out_fd = sys.stdout.fileno()
    try:
        while True:
            readable, _, _ = select.select([in_fd, sfd], [], [])
            if in_fd in readable:
                payload = read_frame(in_fd, MAX_BYTES)
                if payload is None:
                    break
                write_frame(sfd, attach_token(payload))
            if sfd in readable:
                payload = read_frame(sfd, MAX_CHROME_OUT_BYTES)
                if payload is None:
                    break
                write_frame(out_fd, payload)
    except (BrokenPipeError, OSError):
        pass
    finally:
        sock.close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
