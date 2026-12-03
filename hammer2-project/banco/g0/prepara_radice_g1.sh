#!/bin/sh
# prepara_radice_g1.sh DISCO TAR -- dentro la VM di prova: un volume HAMMER2 con il PFS ROOT su DISCO (un'immagine
# di prova aggiunta alla VM, mai un disco vero) e dentro il world del tar. Rifiuta un disco che ha gia' una tabella
# delle partizioni. Il volume poi e' l'unico disco della VM di G1 (vtbd0), quindi la radice e' /dev/vtbd0p1@ROOT.
set -eu
D=${1:?disco, es. vtbd3}; T=${2:?tar}
[ -c "/dev/$D" ] || { echo "manca /dev/$D"; exit 1; }
[ -f "$T" ] || { echo "manca $T"; exit 1; }
if gpart show "$D" > /dev/null 2>&1; then echo "$D ha gia' una tabella delle partizioni: non lo tocco"; exit 1; fi
echo "disco $D: $(diskinfo "$D" | awk '{print $3 / 1073741824 " GiB"}')"
gpart create -s gpt "$D"
gpart add -t dragonfly-hammer2 -a 1m "$D"
gpart show "$D"
newfs_hammer2 -L ROOT "/dev/${D}p1"
mkdir -p /mnt/r
mount -t hammer2 "/dev/${D}p1@ROOT" /mnt/r
mount -p | grep -w /mnt/r
tar -C /mnt/r -xpf "$T"
echo "file nel PFS ROOT: $(find /mnt/r -xdev | wc -l)"
cat /mnt/r/etc/fstab
sync
umount /mnt/r
fsck_hammer2 "/dev/${D}p1@ROOT" > /root/fsck-radice-g1.txt 2>&1 && echo "fsck_hammer2 rc=0" || echo "fsck_hammer2 rc=$?"
