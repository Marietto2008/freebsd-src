#!/usr/bin/env python3
# d7_prepara.py -- prova D7 (zone di riserva), sull'HOST a VM spenta.
# Per ogni immagine sorgente (sola lettura) e per ogni zona z valida: copia col block cloning di ZFS
# (copy_file_range, istantanea) in <volume>-zona<z>.img, poi azzera il magic delle ALTRE tre intestazioni, cosi'
# il mount e fsck_hammer2 (senza -f) usano proprio la zona z. Stampa mirror_tid e freemap_tid di ogni zona.
# Uso: d7_prepara.py <cartella>   (contiene disco-h2-g0a-dopo5500.img e disco-h2-g0b-dopo5500.img)  [claude 26/11/2026]
import os, struct, sys

ZONA = 2 * 1024 ** 3
MAGIC = 0x48414d3205172011
d = sys.argv[1]
for vol in ('g0a', 'g0b'):
    src = os.path.join(d, 'disco-h2-%s-dopo5500.img' % vol)
    size = os.path.getsize(src)
    zone = {}
    with open(src, 'rb') as f:
        for z in range(4):
            if z * ZONA >= size:
                continue
            f.seek(z * ZONA)
            h = f.read(0x98)
            magic, = struct.unpack_from('<Q', h, 0)
            mtid, = struct.unpack_from('<Q', h, 0x78)
            ftid, = struct.unpack_from('<Q', h, 0x90)
            zone[z] = (magic == MAGIC, mtid, ftid)
    best = max((z for z in zone if zone[z][0]), key=lambda z: zone[z][1])
    for z in sorted(zone):
        ok, mtid, ftid = zone[z]
        print('%s zona %d magic %s mirror_tid %016x freemap_tid %016x%s' %
              (vol, z, 'ok' if ok else 'NO', mtid, ftid, ' (best)' if z == best else ''))
    for z in sorted(zone):
        if not zone[z][0]:
            continue
        dst = os.path.join(d, 'disco-h2-%s-zona%d.img' % (vol, z))
        if os.path.exists(dst):
            sys.exit('esiste gia\' ' + dst)
        with open(src, 'rb') as fi, open(dst, 'xb') as fo:
            n = 0
            while n < size:
                k = os.copy_file_range(fi.fileno(), fo.fileno(), size - n)
                if k == 0:
                    break
                n += k
        if os.path.getsize(dst) != size:
            sys.exit('copia corta ' + dst)
        with open(dst, 'r+b') as fo:
            for o in zone:
                if o != z:
                    fo.seek(o * ZONA)
                    fo.write(b'\0' * 8)
        print('pronta %s (valida solo la zona %d)' % (dst, z))
