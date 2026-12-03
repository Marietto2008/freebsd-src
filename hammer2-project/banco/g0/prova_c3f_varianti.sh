#!/bin/sh
# prova_c3f_varianti.sh -- G3 C3f: «cp sorgente destinazione» su HAMMER2 ha dato una destinazione tutta a zeri.
# Varianti: A sorgente fresca (dati in cache) + destinazione esistente da 3 GiB; B sorgente gia' scritta su disco +
# destinazione esistente; C come A ma con cat (niente copy_file_range); D sorgente fresca + destinazione esistente
# piccola (1 MiB). Ogni variante 3 volte. File in /var/g5.
set -u
D=/var/g5; mkdir -p $D; cd $D || exit 1
fresca() {	# fresca <file>: 3 GiB sparsi con dati a 0 e a 2 GiB, appena scritti
	truncate -s 3g "$1"
	printf 'HAMMER2X' | dd of="$1" bs=1 seek=0 conv=notrunc 2>/dev/null
	printf 'HAMMER2Y' | dd of="$1" bs=1 seek=2147483648 conv=notrunc 2>/dev/null
}
esito() { a=$(sha256 -q "$1" | cut -c1-12); b=$(sha256 -q "$2" | cut -c1-12); if [ "$a" = "$b" ]; then echo UGUALI; else echo "DIVERSE (origine $a copia $b)"; fi; }
for g in 1 2 3; do
	fresca a-src; fresca a-dst; sync; sleep 3; fresca a-src; cp a-src a-dst; echo "A$g fresca -> esistente 3G (cp): $(esito a-src a-dst)"
	fresca b-src; fresca b-dst; sync; sleep 6; cp b-src b-dst; echo "B$g scritta -> esistente 3G (cp): $(esito b-src b-dst)"
	fresca c-dst; sync; sleep 3; fresca c-src; cat c-src > c-dst; echo "C$g fresca -> esistente 3G (cat): $(esito c-src c-dst)"
	dd if=/dev/random of=d-dst bs=1m count=1 2>/dev/null; sync; sleep 3; fresca d-src; cp d-src d-dst; echo "D$g fresca -> esistente 1M (cp): $(esito d-src d-dst)"
done
