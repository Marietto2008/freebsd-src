#!/usr/bin/env python3
"""sostituisci.py RADICE LOADER GPTHAMMER2BOOT LOADER.CONF [FSTAB] -- per disco_bios.sh: nella radice clonata con hard
link sostituisce boot/loader, boot/loader_lua, boot/gpthammer2boot e boot/loader.conf con file NUOVI (scritti
accanto e rinominati sopra il collegamento: l'originale della cartella di partenza non cambia) e aggiorna il
METALOG (size= del loader, voce di gpthammer2boot), anch'esso riscritto e rinominato.   [claude 06/12/2026]
"""
import os, re, shutil, sys

radice, loader, boot, conf = sys.argv[1:5]
fstab = sys.argv[5] if len(sys.argv) > 5 else None
if not os.path.isdir(os.path.join(radice, "boot")):
    raise SystemExit("radice senza boot/: %s" % radice)

def nuovo(sorgente, relativo, modo):
    dest = os.path.join(radice, relativo)
    tmp = dest + ".nuovo"
    shutil.copyfile(sorgente, tmp)
    os.chmod(tmp, modo)
    os.replace(tmp, dest)
    print("sostituito %s (%d byte)" % (relativo, os.path.getsize(dest)))

nuovo(loader, "boot/loader", 0o555)
nuovo(loader, "boot/loader_lua", 0o555)
nuovo(boot, "boot/gpthammer2boot", 0o444)
nuovo(conf, "boot/loader.conf", 0o644)
if fstab:
    nuovo(fstab, "etc/fstab", 0o644)

ml = os.path.join(radice, "METALOG")
sz = str(os.path.getsize(loader))
righe = []
for l in open(ml):
    if l.startswith(("./boot/loader ", "./boot/loader_lua ")):
        l = re.sub(r"size=\d+", "size=" + sz, l)
    if l.startswith("./boot/gpthammer2boot "):
        continue
    righe.append(l)
righe.append("./boot/gpthammer2boot type=file uname=root gname=wheel mode=0444 tags=package=bootloader\n")
righe.sort()
with open(ml + ".nuovo", "w") as f:
    f.writelines(righe)
os.replace(ml + ".nuovo", ml)
print("METALOG: %d voci, loader size=%s" % (len(righe), sz))
