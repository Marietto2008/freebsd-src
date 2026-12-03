#!/usr/bin/env python3
# togli_controlli.py IMMAGINE -- P4 S3: in un'immagine HAMMER2 di PROVA (un volume, senza partizioni) porta a
# CHECK_NONE il codice di controllo di ogni blockref raggiungibile dal super-root (inode, indiretti, dirent, dati),
# riscrivendo i blocchi che li contengono, e ricalcola le tre CRC delle intestazioni del volume. Serve al fuzzing:
# con i codici, quasi ogni modifica ai meta-dati viene respinta dalla verifica prima di arrivare al parser.
# Lavora SUL POSTO: usarlo solo su una copia.   [claude 30/11/2026]
import struct, sys

IMG = sys.argv[1]
f = open(IMG, 'r+b')
BREF = 128
seen = set()

def crc32c(data):
    # iscsi_crc32: CRC32C, init ~0, finale ~
    crc = 0xffffffff
    for b in data:
        crc ^= b
        for _ in range(8):
            crc = (crc >> 1) ^ (0x82F63B78 & -(crc & 1))
    return crc ^ 0xffffffff

def uncheck_array(buf, base, count):
    """Porta a NONE i bref di buf[base : base+count*128]; ritorna l'elenco dei bref (copie) da visitare."""
    figli = []
    for i in range(count):
        o = base + i * BREF
        t = buf[o]
        if t == 0:
            continue
        buf[o + 1] = buf[o + 1] & 0x0f          # check (nibble alto) = NONE, compressione invariata
        figli.append(bytes(buf[o:o + BREF]))
    return figli

def visita(bref, depth=0):
    t = bref[0]
    data_off = struct.unpack_from('<Q', bref, 32)[0]
    radix = data_off & 0x3f
    if radix == 0 or depth > 40:
        return
    off = data_off & ~0x3f
    size = 1 << radix
    if (off, t) in seen:
        return
    seen.add((off, t))
    if t == 1:  # INODE: 1 KiB; blockset a 0x200 se non DIRECTDATA (op_flags a 0x51)
        f.seek(off); buf = bytearray(f.read(size))
        if buf[0x51] & 0x01:
            return
        figli = uncheck_array(buf, 0x200, 4)
        f.seek(off); f.write(buf)
        for c in figli:
            visita(c, depth + 1)
    elif t == 2:  # INDIRECT
        f.seek(off); buf = bytearray(f.read(size))
        figli = uncheck_array(buf, 0, size // BREF)
        f.seek(off); f.write(buf)
        for c in figli:
            visita(c, depth + 1)
    # DATA, DIRENT: foglie

f.seek(0)
vh = bytearray(f.read(65536))
assert struct.unpack_from('<Q', vh, 0)[0] == 0x48414d3205172011, 'non e\' un volume HAMMER2 (o ha partizioni)'
figli = uncheck_array(vh, 0x200, 4)
for c in figli:
    visita(c)
# CRC: settore 1 (icrc_sects[6] a 0x1E0+6*4), poi settore 0 (icrc_sects[7]), poi l'intestazione intera (0xFFFC)
struct.pack_into('<I', vh, 0x1E0 + 6 * 4, crc32c(vh[512:1024]))
struct.pack_into('<I', vh, 0x1E0 + 7 * 4, crc32c(vh[0:508]))
struct.pack_into('<I', vh, 0xFFFC, crc32c(vh[0:65532]))
f.seek(0); f.write(vh)
f.close()
print(f'blocchi riscritti: {len(seen)}')
