#!/usr/bin/env python3
# blockref_tid.py -- legge blocchi indiretti HAMMER2 (128 blockref da 128 byte) estratti in file da 16 KiB e
# stampa, per ciascuno: blockref non vuoti, mirror_tid massimo, modify_tid massimo, e i 3 modify_tid piu' alti.
# Layout (hammer2_disk.h, struct hammer2_blockref): type u8 @0, key u64 @8, mirror_tid u64 @16,
# modify_tid u64 @24, data_off u64 @32.  Uso: blockref_tid.py file...   [claude 25/11/2026]
import struct
import sys

for path in sys.argv[1:]:
    with open(path, 'rb') as f:
        b = f.read()
    refs = []
    for i in range(len(b) // 128):
        r = b[i * 128:(i + 1) * 128]
        t = r[0]
        if t == 0:
            continue
        key, mir, mod, off = struct.unpack_from('<QQQQ', r, 8)
        refs.append((t, key, mir, mod, off))
    if not refs:
        print(f'{path}: nessun blockref')
        continue
    mods = sorted({x[3] for x in refs}, reverse=True)[:3]
    print(f'{path}: brefs={len(refs)} max_mirror={max(x[2] for x in refs):x} '
          f'max_modify={max(x[3] for x in refs):x} top_modify={[hex(m) for m in mods]}')
