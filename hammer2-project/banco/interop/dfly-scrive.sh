#!/bin/sh
# dfly-scrive.sh -- interop (brief 5.2), DENTRO DragonFly 6.4.2: scritture sul volume creato da FreeBSD
# (da0, PFS DATA): file nuovi (anche in una cartella con compressione zlib:6), un troncamento, una
# sovrascrittura in mezzo a un file lz4, una rinomina di cartella, un'aggiunta in coda a un collegamento fisico, uno
# snapshot e un bulkfree; poi il manifesto MANIFESTO.dfly dentro il volume, smontaggio e fsck_hammer2.
# Nessuna cancellazione (regola dell'utente).   [claude 03/12/2026]
set -e
umount /tmp/s 2>/dev/null || true
umount /tmp/d 2>/dev/null || true
mount_hammer2 /dev/da0@DATA /tmp/d
mkdir -p /tmp/d/dfly/man1 /tmp/d/dfly/zlib
cp -Rp /usr/share/man/man1/. /tmp/d/dfly/man1/
hammer2 setcomp zlib:6 /tmp/d/dfly/zlib
cp -p /etc/services /etc/protocols /tmp/d/dfly/zlib/
dd if=/dev/random of=/tmp/d/dfly/nuovo.bin bs=1m count=120 2>/dev/null
truncate -s 52428800 /tmp/d/grande.bin
dd if=/dev/random of=/tmp/d/compr/lz4/casuale bs=1m count=2 seek=3 conv=notrunc 2>/dev/null
mv /tmp/d/piccoli /tmp/d/piccoli-rinominati
echo aggiunta >> /tmp/d/link/ls-fisico
sync
hammer2 snapshot /tmp/d DATA.snap-dfly
hammer2 bulkfree /tmp/d 2>&1 | tail -1
sh /tmp/manifesto-x.sh /tmp/d > /tmp/MANIFESTO.dfly
cp /tmp/MANIFESTO.dfly /tmp/d/MANIFESTO.dfly
hammer2 -s /tmp/d pfs-list
df -h /tmp/d
sync
umount /tmp/d
fsck_hammer2 /dev/da0 > /tmp/fsck-dopo-dfly.txt 2>&1 && echo "fsck dopo le scritture di DragonFly rc=0" || echo "fsck dopo le scritture di DragonFly rc=$?"
tail -c 200 /tmp/fsck-dopo-dfly.txt | tr '\r' '\n' | tail -1
echo "voci nel manifesto DragonFly: $(wc -l < /tmp/MANIFESTO.dfly)"
