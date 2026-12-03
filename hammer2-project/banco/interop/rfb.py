#!/usr/bin/env python3
"""rfb.py -- interop (brief 5.2): a minimal RFB client for the bhyve framebuffer of a VM (no authentication),
standard library only. [claude 03/12/2026]

  rfb.py PORT foto FILE.png        the whole screen, as PNG
  rfb.py PORT scrivi 'TEXT'        types TEXT, then Enter (keysym of each character; Enter = 0xff0d)
  rfb.py PORT tasto NAME           one key: Enter, Escape, BackSpace, Tab, Up, Down, F1..F12
"""
import socket
import struct
import sys
import time
import zlib

KEYS = {"Enter": 0xff0d, "Escape": 0xff1b, "BackSpace": 0xff08, "Tab": 0xff09, "Up": 0xff52, "Down": 0xff54,
        "Left": 0xff51, "Right": 0xff53, **{"F%d" % i: 0xffbd + i for i in range(1, 13)}}


def recvn(s, n):
    b = b""
    while len(b) < n:
        c = s.recv(n - len(b))
        if not c:
            raise EOFError("connection closed")
        b += c
    return b


def connect(port):
    s = socket.create_connection(("127.0.0.1", port), timeout=30)
    recvn(s, 12)
    s.sendall(b"RFB 003.008\n")
    n = recvn(s, 1)[0]
    types = recvn(s, n)
    if 1 not in types:
        raise SystemExit("server wants authentication: %r" % types)
    s.sendall(b"\x01")
    if struct.unpack(">I", recvn(s, 4))[0] != 0:
        raise SystemExit("security handshake failed")
    s.sendall(b"\x01")          # ClientInit, shared
    w, h = struct.unpack(">HH", recvn(s, 4))
    recvn(s, 16)                # pixel format
    recvn(s, struct.unpack(">I", recvn(s, 4))[0])   # name
    # 32 bpp, depth 24, little endian, true colour, red at 16, green at 8, blue at 0; Raw encoding only
    s.sendall(struct.pack(">BxxxBBBBHHHBBBxxx", 0, 32, 24, 0, 1, 255, 255, 255, 16, 8, 0))
    s.sendall(struct.pack(">BxHi", 2, 1, 0))
    return s, w, h


def foto(port, path):
    s, w, h = connect(port)
    s.sendall(struct.pack(">BBHHHH", 3, 0, 0, 0, w, h))
    fb = bytearray(w * h * 4)
    while True:
        t = recvn(s, 1)[0]
        if t == 0:
            break
        if t == 2:              # bell
            continue
        raise SystemExit("unexpected message %d" % t)
    recvn(s, 1)
    nrect = struct.unpack(">H", recvn(s, 2))[0]
    for _ in range(nrect):
        x, y, rw, rh, enc = struct.unpack(">HHHHi", recvn(s, 12))
        if enc != 0:
            raise SystemExit("encoding %d" % enc)
        data = recvn(s, rw * rh * 4)
        for row in range(rh):
            o = ((y + row) * w + x) * 4
            fb[o:o + rw * 4] = data[row * rw * 4:(row + 1) * rw * 4]
    s.close()
    raw = bytearray()
    for row in range(h):
        raw.append(0)
        line = fb[row * w * 4:(row + 1) * w * 4]
        for i in range(0, len(line), 4):
            raw += bytes((line[i + 2], line[i + 1], line[i]))   # BGRX -> RGB
    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xffffffff)
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + \
        chunk(b"IDAT", zlib.compress(bytes(raw), 6)) + chunk(b"IEND", b"")
    with open(path, "wb") as f:
        f.write(png)
    print("%s %dx%d" % (path, w, h))


def keys(port, syms):
    s, w, h = connect(port)
    for k in syms:
        s.sendall(struct.pack(">BBxxI", 4, 1, k))
        time.sleep(0.02)
        s.sendall(struct.pack(">BBxxI", 4, 0, k))
        time.sleep(0.02)
    time.sleep(0.2)
    s.close()


def main():
    port, cmd = int(sys.argv[1]), sys.argv[2]
    if cmd == "foto":
        foto(port, sys.argv[3])
    elif cmd == "scrivi":
        keys(port, [ord(c) for c in sys.argv[3]] + [KEYS["Enter"]])
    elif cmd == "tasto":
        keys(port, [KEYS[sys.argv[3]]])
    else:
        raise SystemExit(__doc__)


if __name__ == "__main__":
    main()
