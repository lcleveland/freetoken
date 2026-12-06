# Edit one of the frontend assets Tauri embeds (brotli-compressed) in the app binary.
# usage: patch-asset.py BINARY OLD NEW  -- OLD must occur exactly once across all .js assets.
#
# Tauri stores assets as a table of (&str path, &[u8] brotli blob) in .data.rel.ro;
# in a PIE every pointer there is an R_X86_64_RELATIVE addend, while the lengths
# sit in place. The recompressed blob is written over the old one, so it must not
# be larger; only the length field changes.
import re
import struct
import sys

import brotli

path, old, new = sys.argv[1], sys.argv[2].encode(), sys.argv[3].encode()
d = bytearray(open(path, "rb").read())

phoff, = struct.unpack_from("<Q", d, 0x20)
phnum, = struct.unpack_from("<H", d, 0x38)
segs = []
for i in range(phnum):
    typ, _, off, va, _, fsz, _, _ = struct.unpack_from("<IIQQQQQQ", d, phoff + 56 * i)
    if typ == 1:  # PT_LOAD
        segs.append((off, va, fsz))


def o2v(o):
    return next(va + o - off for off, va, fsz in segs if off <= o < off + fsz)


def v2o(v):
    return next(off + v - va for off, va, fsz in segs if va <= v < va + fsz)


shoff, = struct.unpack_from("<Q", d, 0x28)
shnum, = struct.unpack_from("<H", d, 0x3C)
rel = {}
for i in range(shnum):
    _, typ, _, _, off, size, *_ = struct.unpack_from("<IIQQQQIIQQ", d, shoff + 64 * i)
    if typ == 4:  # SHT_RELA
        for j in range(off, off + size, 24):
            ro, info, addend = struct.unpack_from("<QQq", d, j)
            if info & 0xFFFFFFFF == 8:  # R_X86_64_RELATIVE
                rel[ro] = addend
by_addend = {}
for ro, addend in rel.items():
    by_addend.setdefault(addend, []).append(ro)

hits = []
for m in re.finditer(rb"/assets/[A-Za-z0-9_.-]+\.js", bytes(d)):
    key = m.group(0)
    for ro in by_addend.get(o2v(m.start()), []):
        if struct.unpack_from("<Q", d, v2o(ro + 8))[0] != len(key) or ro + 16 not in rel:
            continue
        blob_off = v2o(rel[ro + 16])
        len_off = v2o(ro + 24)
        blob_len, = struct.unpack_from("<Q", d, len_off)
        js = brotli.decompress(bytes(d[blob_off : blob_off + blob_len]))
        n = js.count(old)
        if n:
            hits.append((key, n, blob_off, len_off, blob_len, js))

if len(hits) != 1 or hits[0][1] != 1:
    sys.exit(f"patch-asset: expected OLD exactly once, found {[(h[0], h[1]) for h in hits]}")
key, _, blob_off, len_off, blob_len, js = hits[0]
packed = brotli.compress(js.replace(old, new), quality=11)
if len(packed) > blob_len:
    sys.exit(f"patch-asset: recompressed {key} is {len(packed)} bytes, slot holds {blob_len}")
d[blob_off : blob_off + len(packed)] = packed
struct.pack_into("<Q", d, len_off, len(packed))
open(path, "wb").write(d)
print(f"patch-asset: patched {key.decode()} ({blob_len} -> {len(packed)} bytes)")
