#!/bin/sh
# prova_copia_sparsa.sh -- dentro la VM con radice HAMMER2: un file sparso appena scritto (dati ancora in cache),
# copiato subito con cp (copy_file_range, che salta i buchi via SEEK_DATA/SEEK_HOLE): la copia e' uguale?
# Ipotesi nata in G3 C3f (30/11): una copia fatta subito dopo la scrittura aveva zeri al posto dei dati. File in /var/g3.
set -u
cd /var/g3 || exit 1
for giro in 1 2 3 4 5; do
	s="sorg-$giro.img"; c="copia-$giro.img"
	truncate -s 3g "$s"
	printf 'HAMMER2X' | dd of="$s" bs=1 seek=0 conv=notrunc 2>/dev/null
	printf 'HAMMER2Y' | dd of="$s" bs=1 seek=2147483648 conv=notrunc 2>/dev/null
	cp "$s" "$c"
	a=$(sha256 -q "$s" | cut -c1-12); b=$(sha256 -q "$c" | cut -c1-12)
	if [ "$a" = "$b" ]; then e=UGUALI; else e=DIVERSE; fi
	echo "giro $giro: origine $a copia $b $e | primi byte della copia: $(dd if="$c" bs=8 count=1 2>/dev/null | od -An -c | tr -s ' ')"
done
sync; sleep 6
cp sorg-1.img copia-1b.img
echo "dopo sync, nuova copia di sorg-1: $(sha256 -q copia-1b.img | cut -c1-12) (origine $(sha256 -q sorg-1.img | cut -c1-12))"
