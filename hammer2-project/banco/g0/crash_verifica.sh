#!/bin/sh
# crash_verifica.sh -- G0 5.2 «crash consistency», DENTRO la VM, subito dopo l'avvio che segue un crash:
#   1. fsck_hammer2 completo (tutte le zone, -f: non si ferma al primo errore) sui due volumi NON montati;
#   2. montaggio dei due volumi;
#   3. ogni marcatore ricevuto dall'host (righe «OK <percorso> <byte> <sha256> fine» su stdin) e' intatto;
#   4. pulizia: via le cartelle dei giri piu' vecchi di <tieni-dal-giro>.
# Esce 0 solo se tutto e' pulito; altrimenti 1 e lascia tutto com'e' (registri in /root/g0/crash/).
# Uso: sh crash_verifica.sh <giro> <tieni-dal-giro> < marcatori   [claude 23/11/2026]
set -u
GIRO=${1:?giro}
TIENI=${2:?tieni-dal-giro}
R=/root/g0/crash
mkdir -p $R
esito=0

for c in a:vtbd1 b:vtbd2; do
	m="/mnt/h2${c%%:*}"; d="/dev/${c#*:}"
	if mount | grep -q " on $m "; then echo "ERRORE $m gia' montato prima del fsck"; exit 1; fi
	fsck_hammer2 -f "$d" > "$R/fsck-$GIRO-${c#*:}.log" 2>&1
	rc=$?
	echo "FSCK ${c#*:} rc=$rc"
	if [ $rc != 0 ]; then
		esito=1
		tr '\r' '\n' < "$R/fsck-$GIRO-${c#*:}.log" | grep -v -E '^ *[0-9]+ blockref' | tail -20
	else
		: > "$R/fsck-$GIRO-${c#*:}.log"
	fi
done
# niente montaggio dopo un fsck sporco: il recupero al mount e la sync dopo scrivono, e la prossima intestazione
# cade proprio sulla zona piu' vecchia, quella che di solito ha l'errore (giro 2047, 25/11/2026)  [claude]
[ $esito = 0 ] || { echo "ESITO fsck con errori (volumi NON montati)"; exit 1; }
for c in a:vtbd1 b:vtbd2; do
	mount -t hammer2 "/dev/${c#*:}@DATA" "/mnt/h2${c%%:*}" || { echo "ERRORE mount /dev/${c#*:}"; exit 1; }
done

tot=0; persi=0; rotti=0
while read -r ok f n h fine; do
	[ "$ok" = OK ] && [ "$fine" = fine ] || continue
	tot=$((tot + 1))
	if [ ! -f "$f" ]; then
		persi=$((persi + 1)); echo "PERSO $f"
	else
		s=$(stat -f %z "$f"); x=$(sha256 -q "$f")
		if [ "$s" != "$n" ] || [ "$x" != "$h" ]; then
			rotti=$((rotti + 1)); echo "ROTTO $f byte $s/$n sha $x/$h"
		fi
	fi
done
echo "MARCATORI verificati=$tot persi=$persi rotti=$rotti"
[ $persi = 0 ] && [ $rotti = 0 ] || exit 1

for d in /mnt/h2a/crash/it*; do
	[ -d "$d" ] || continue
	j=${d##*/it}
	[ "$j" -lt "$TIENI" ] && rm -rf "$d"
done
echo "ESITO pulito"
exit 0
