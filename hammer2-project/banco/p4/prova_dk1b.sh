#!/bin/sh
# prova_dk1b.sh [FILE] -- D-K1 seconda parte, dentro la VM: FILE (default /root/insieme/kernel) estratto con tar nelle
# cartelle c-<comp>-k-<check> nello stesso ordine di prepara_rif.sh, poi umount/mount -o ro e confronto con l'originale.
# Volume su md(4) (/var/dk1b). Righe «DK1B: ...».   [claude 30/11/2026]
set -u
F=${1:-/root/insieme/kernel}
D=/var/dk1b; mkdir -p $D
truncate -s 4g $D/b.img; u=$(mdconfig -a -t vnode -f $D/b.img)
case "$u" in md[0-9]*) ;; *) echo "DK1B: mdconfig fallito"; exit 1 ;; esac
newfs_hammer2 -L DATA /dev/$u > /dev/null
mkdir -p /mnt/dk1b; mount -t hammer2 /dev/$u@DATA /mnt/dk1b
S=$(dirname $F); B=$(basename $F); O=$(sha256 -q $F)
for c in none autozero lz4 zlib; do for k in none disabled crc32 xxhash64 sha192; do
	d=/mnt/dk1b/c-$c-k-$k; mkdir $d; hammer2 setcomp $c $d > /dev/null; hammer2 setcheck $k $d > /dev/null
	tar -C $S -cf - $B | tar -C $d -xpf -
done; done
umount /mnt/dk1b; mount -t hammer2 -o ro /dev/$u@DATA /mnt/dk1b
for c in none autozero lz4 zlib; do for k in none disabled crc32 xxhash64 sha192; do
	[ "$(sha256 -q /mnt/dk1b/c-$c-k-$k/$B)" = "$O" ] || echo "DK1B: c-$c-k-$k/$B SBAGLIATO"
done; done
echo "DK1B: fine"
umount /mnt/dk1b; mdconfig -d -u "${u#md}"
