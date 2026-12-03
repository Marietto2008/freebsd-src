#!/bin/sh
# crash_verifica_g1.sh GIRO TIENI -- G1e, DENTRO la VM h2radice, subito dopo l'avvio che segue un crash. La radice
# e' gia' stata controllata da fsck(8) al boot (passno 1: con errori la VM resta in utente singolo e l'host non
# arriva a ssh). Qui: 1. la radice e' /dev/vtbd0p1@ROOT in scrittura; 2. ogni marcatore ricevuto dall'host (stdin)
# e' intatto; 3. via le cartelle dei giri piu' vecchi di TIENI. Esce 0 solo se tutto e' pulito.
set -u
GIRO=${1:?giro}; TIENI=${2:?tieni-dal-giro}
r=$(mount -p | awk '$2 == "/" {print $1, $3, $4}')
[ "$r" = "/dev/vtbd0p1@ROOT hammer2 rw" ] || { echo "RADICE inattesa: $r"; exit 1; }
echo "RADICE $r"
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
for d in /var/crash-g1/it*; do
	[ -d "$d" ] || continue
	j=${d##*/it}
	[ "$j" -lt "$TIENI" ] && rm -rf "$d"
done
echo "ESITO pulito"
exit 0
