#!/bin/sh
# prova_dk1.sh -- D-K1, dentro la VM h2prova: un file da 64 KiB scritto con UNA o con DUE write() (62464 + 3072 byte,
# come tar) in cartelle con check none / disabled / xxhash64, comp none e lz4; poi umount, mount, sha256 confrontato
# con l'originale. Volume su md(4) (file in /var/dk1). Righe «DK1: ...».   [claude 30/11/2026]
set -u
D=/var/dk1; mkdir -p $D
dd if=/dev/random of=$D/orig bs=64k count=1 2>/dev/null
dd if=$D/orig of=$D/parte1 bs=62464 count=1 2>/dev/null
dd if=$D/orig of=$D/parte2 bs=1 skip=62464 2>/dev/null
O=$(sha256 -q $D/orig)
truncate -s 2g $D/v.img; u=$(mdconfig -a -t vnode -f $D/v.img)
case "$u" in md[0-9]*) ;; *) echo "DK1: mdconfig fallito"; exit 1 ;; esac
newfs_hammer2 -L DATA /dev/$u > /dev/null
mkdir -p /mnt/dk1; mount -t hammer2 /dev/$u@DATA /mnt/dk1
for c in none lz4; do for k in none disabled xxhash64; do
	d=/mnt/dk1/c-$c-k-$k; mkdir $d; hammer2 setcomp $c $d > /dev/null; hammer2 setcheck $k $d > /dev/null
	cp $D/orig $d/una
	cat $D/parte1 > $d/due; cat $D/parte2 >> $d/due
	dd if=$D/parte1 of=$d/due-dd bs=62464 2>/dev/null; dd if=$D/parte2 of=$d/due-dd bs=1024 seek=61 conv=notrunc 2>/dev/null
	mkdir $d/t; tar -C $D -cf - orig | tar -C $d/t -xpf -
	cat $D/parte1 > $d/sync; sync; sleep 1; cat $D/parte2 >> $d/sync
	dd if=$D/parte1 of=$d/sync-dd bs=62464 2>/dev/null; sync; sleep 1
	dd if=$D/parte2 of=$d/sync-dd bs=1024 seek=61 conv=notrunc 2>/dev/null
	mkdir $d/tn; tar -C $D -cf - orig | tar -C $d/tn -xf -
done; done
echo "DK1: prima dello smontaggio: due in c-none-k-none $(sha256 -q /mnt/dk1/c-none-k-none/due | cut -c1-12) (orig ${O%${O#????????????}})"
umount /mnt/dk1; mount -t hammer2 -o ro /dev/$u@DATA /mnt/dk1
for c in none lz4; do for k in none disabled xxhash64; do
	for f in una due due-dd t/orig tn/orig sync sync-dd; do
		s=$(sha256 -q /mnt/dk1/c-$c-k-$k/$f); [ "$s" = "$O" ] && e=GIUSTO || e=SBAGLIATO
		echo "DK1: c-$c-k-$k/$f $e"
	done
done; done
umount /mnt/dk1; mdconfig -d -u "${u#md}"
