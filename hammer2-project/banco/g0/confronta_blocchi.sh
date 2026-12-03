#!/bin/sh
# confronta_blocchi.sh -- sull'host, SOLA LETTURA dell'immagine: estrae blocchi da 16 KiB agli offset dati e li
# confronta col primo (quanti byte diversi). Uso: sh confronta_blocchi.sh <immagine> <cartella-uscita> <off-hex>...
# [claude 25/11/2026]
set -u
IMG=${1:?immagine}
OUTD=${2:?cartella di uscita}
shift 2
[ -f "$IMG" ] || { echo "manca $IMG"; exit 1; }
[ -n "$OUTD" ] && [ -d "$OUTD" ] || { echo "cartella di uscita assente: $OUTD"; exit 1; }
for o in "$@"; do
	dd if="$IMG" of="$OUTD/blk-$o.bin" bs=16k skip=$(( 0x$o / 16384 )) count=1 2>/dev/null
	echo "$o sha256 $(sha256 -q "$OUTD/blk-$o.bin" | cut -c1-16)"
done
primo=$1
shift
for o in "$@"; do
	echo "$primo contro $o: byte diversi $(cmp -l "$OUTD/blk-$primo.bin" "$OUTD/blk-$o.bin" | wc -l | tr -d ' ')"
done
