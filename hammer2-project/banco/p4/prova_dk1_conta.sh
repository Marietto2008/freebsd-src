#!/bin/sh
# prova_dk1_conta.sh [N] -- D-K1, dentro la VM: per comp none/lz4/zlib x check none/disabled/xxhash64, N file da 64 KiB
# scritti come «62464 byte, sync, altri 3072 in append»; poi umount, mount -o ro e conteggio dei file sbagliati.
# Volume su md(4) (/var/dk1). Righe «DK1C: ...».   [claude 30/11/2026]
set -u
N=${1:-10}
D=/var/dk1; mkdir -p $D
truncate -s 2g $D/c.img; u=$(mdconfig -a -t vnode -f $D/c.img)
case "$u" in md[0-9]*) ;; *) echo "DK1C: mdconfig fallito"; exit 1 ;; esac
newfs_hammer2 -L DATA /dev/$u > /dev/null
mkdir -p /mnt/dk1; mount -t hammer2 /dev/$u@DATA /mnt/dk1
i=0
while [ $i -lt $N ]; do
	dd if=/dev/random of=$D/o$i bs=64k count=1 2>/dev/null
	dd if=$D/o$i of=$D/p1-$i bs=62464 count=1 2>/dev/null
	dd if=$D/o$i of=$D/p2-$i bs=1024 skip=61 2>/dev/null
	i=$((i + 1))
done
for c in none lz4 zlib; do for k in none disabled xxhash64; do
	d=/mnt/dk1/c-$c-k-$k; mkdir $d; hammer2 setcomp $c $d > /dev/null; hammer2 setcheck $k $d > /dev/null
	i=0
	while [ $i -lt $N ]; do
		cat $D/p1-$i > $d/f$i; sync; cat $D/p2-$i >> $d/f$i
		i=$((i + 1))
	done
done; done
umount /mnt/dk1; mount -t hammer2 -o ro /dev/$u@DATA /mnt/dk1
for c in none lz4 zlib; do for k in none disabled xxhash64; do
	i=0; s=0
	while [ $i -lt $N ]; do
		[ "$(sha256 -q /mnt/dk1/c-$c-k-$k/f$i)" = "$(sha256 -q $D/o$i)" ] || s=$((s + 1))
		i=$((i + 1))
	done
	echo "DK1C: c-$c-k-$k sbagliati $s/$N"
done; done
umount /mnt/dk1; mdconfig -d -u "${u#md}"
