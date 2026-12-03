#!/bin/sh
# prepara_fuzz.sh -- P4 S3, dentro la VM h2prova: due immagini HAMMER2 piccole (64 MiB, su md(4), file in /var/fz) come
# base del fuzzing del lettore del loader: fz-none.img (check none ovunque, comp none/lz4/zlib per cartella: le
# mutazioni arrivano in profondita' nel parser) e fz-xx.img (check xxhash64, il default). In ognuna: file piccoli e
# incorporati, testo comprimibile, dati casuali, una cartella con 300 voci, nomi lunghi, collegamenti simbolici,
# cartelle profonde, un file sparso e un secondo PFS (ALTRO). Poi l'elenco del kernel come in elenco_kernel.sh.
set -eu
F=/var/fz; mkdir -p $F
S=$F/insieme
if [ ! -d $S ]; then
	mkdir -p $S/tante $S/a/b/c/d/e/f/g/h
	for n in 1 100 512 513 4096 70000; do dd if=/dev/random of=$S/casuale-$n bs=$n count=1 2>/dev/null; done
	jot 40000 > $S/testo
	i=0; while [ $i -lt 300 ]; do echo $i > $S/tante/v$i; i=$((i + 1)); done
	echo lungo > "$S/$(jot -b x 200 | tr -d '\n')"
	echo fondo > $S/a/b/c/d/e/f/g/h/file
	truncate -s 1m $S/sparso; printf 'X' | dd of=$S/sparso bs=1 seek=600000 conv=notrunc 2>/dev/null
	ln -s testo $S/l1; ln -s ../../testo $S/a/b/l2; ln -s /comp-lz4/testo $S/l3; ln -s l1 $S/l4
fi
for nome in none xx; do
	[ -e $F/fz-$nome.img ] && { echo "$F/fz-$nome.img esiste gia'"; exit 1; }
	truncate -s 64m $F/fz-$nome.img; u=$(mdconfig -a -t vnode -f $F/fz-$nome.img)
	newfs_hammer2 -L DATA /dev/$u > /dev/null
	mkdir -p /mnt/fz; mount -t hammer2 /dev/$u@DATA /mnt/fz
	if [ $nome = none ]; then k=none; else k=xxhash64; fi
	for c in none lz4 zlib; do
		mkdir /mnt/fz/comp-$c; hammer2 setcomp $c /mnt/fz/comp-$c > /dev/null; hammer2 setcheck $k /mnt/fz/comp-$c > /dev/null
		tar -C $S -cf - . | tar -C /mnt/fz/comp-$c -xpf -
	done
	hammer2 -s /mnt/fz pfs-create ALTRO > /dev/null
	umount /mnt/fz; mdconfig -d -u "${u#md}"
	echo "$F/fz-$nome.img pronto"
done
