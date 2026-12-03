#!/bin/sh
# fbsd-scrive.sh -- interop (brief 5.2), DENTRO FreeBSD (kernel HAMMER2 #36): scritture sul volume creato da DragonFly
# (secondo disco vtbd1, PFS DATA): file nuovi (anche in una cartella con compressione zlib:6), un troncamento, una
# sovrascrittura in mezzo a un file lz4, una rinomina di cartella, un'aggiunta in coda a un collegamento fisico, uno
# snapshot e un bulkfree; poi il manifesto MANIFESTO.fbsd dentro il volume, smontaggio e fsck_hammer2.
# Nessuna cancellazione (regola dell'utente).   [claude 03/12/2026]
set -e
umount /mnt/s 2>/dev/null || true
umount /mnt/d 2>/dev/null || true
mount -t hammer2 /dev/vtbd1@DATA /mnt/d
mkdir -p /mnt/d/fbsd/man1 /mnt/d/fbsd/zlib
cp -Rp /usr/share/man/man1/. /mnt/d/fbsd/man1/
hammer2 setcomp zlib:6 /mnt/d/fbsd/zlib
cp -p /etc/services /etc/protocols /mnt/d/fbsd/zlib/
dd if=/dev/random of=/mnt/d/fbsd/nuovo.bin bs=1m count=120 2>/dev/null
truncate -s 50m /mnt/d/grande.bin
dd if=/dev/random of=/mnt/d/compr/lz4/casuale bs=1m count=2 seek=3 conv=notrunc 2>/dev/null
mv /mnt/d/piccoli /mnt/d/piccoli-rinominati
echo aggiunta >> /mnt/d/link/ls-fisico
sync
hammer2 snapshot /mnt/d DATA.snap-fbsd
hammer2 bulkfree /mnt/d 2>&1 | tail -1
sh /root/manifesto-x.sh /mnt/d > /root/MANIFESTO.fbsd
cp /root/MANIFESTO.fbsd /mnt/d/MANIFESTO.fbsd
hammer2 -s /mnt/d pfs-list
df -h /mnt/d
sync
umount /mnt/d
fsck_hammer2 /dev/vtbd1 > /root/fsck-dopo-fbsd.txt 2>&1 && echo "fsck dopo le scritture di FreeBSD rc=0" || echo "fsck dopo le scritture di FreeBSD rc=$?"
tail -c 200 /root/fsck-dopo-fbsd.txt | tr '\r' '\n' | tail -1
echo "voci nel manifesto FreeBSD: $(wc -l < /root/MANIFESTO.fbsd)"
