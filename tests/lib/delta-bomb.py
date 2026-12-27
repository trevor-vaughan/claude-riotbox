#!/usr/bin/env python3
"""Write a small git pack whose objects are huge.

Usage: delta-bomb.py <file> <objects> <copies>

One base blob of 16 MB and <objects> deltas against it. Each delta is a few
hundred bytes and unpacks to <copies> times the base. For
tests/git-box-attacks.venom.yml.
"""
import hashlib
import struct
import sys
import zlib

BASE = b"A" * 0xFFFFFF
REF_DELTA = 7
BLOB = 3
# Copy 0xffffff bytes from offset 0 of the base.
COPY_BASE = bytes([0x80 | 0x10 | 0x20 | 0x40, 0xFF, 0xFF, 0xFF])


def object_header(kind, size):
    byte = (kind << 4) | (size & 15)
    size >>= 4
    out = b""
    while size:
        out += bytes([byte | 0x80])
        byte = size & 0x7F
        size >>= 7
    return out + bytes([byte])


def varint(number):
    out = b""
    while True:
        byte = number & 0x7F
        number >>= 7
        if not number:
            return out + bytes([byte])
        out += bytes([byte | 0x80])


def main():
    path, objects, copies = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
    base_id = hashlib.sha1(b"blob %d\0" % len(BASE) + BASE).digest()
    parts = [object_header(BLOB, len(BASE)) + zlib.compress(BASE, 9)]
    for number in range(objects):
        tail = b"%08d" % number
        delta = varint(len(BASE)) + varint(copies * len(BASE) + len(tail))
        delta += COPY_BASE * copies + bytes([len(tail)]) + tail
        parts.append(object_header(REF_DELTA, len(delta)) + base_id + zlib.compress(delta, 9))
    pack = b"PACK" + struct.pack(">II", 2, len(parts)) + b"".join(parts)
    with open(path, "wb") as out:
        out.write(pack + hashlib.sha1(pack).digest())


main()
