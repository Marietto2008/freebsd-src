#!/bin/sh
# d7_zona.sh -- prova D7 (zone di riserva), DENTRO la VM, su un disco dove e' valida UNA sola intestazione.
#   1. fsck_hammer2 -f -b (-b: solo la zona migliore = l unica valida; senza -b controlla sempre tutte e quattro
#      le intestazioni e fallisce sulle tre azzerate) a volume non montato;
#   2. mount; i marcatori (righe «OK <percorso> <byte> <sha256> fine» su stdin, percorsi /mnt/h2a/...) presenti
#      devono essere intatti; i mancanti si contano per giro;
#   3. due passate di bulkfree: nel dmesg nessun ERR(0[01])->allocated >0, 00->11 critical, CRC errors, aborted;
#   4. scritture e 4 sync (riscrivono le altre tre zone), smontaggio, fsck_hammer2 -f (tutte e quattro le zone).
# Uso: sh d7_zona.sh <dispositivo> <nome> < marcatori      [claude 26/11/2026]
set -u
DEV=${1:?dispositivo}
NOME=${2:?nome}
M=/mnt/d7
R=/root/g0/d7
mkdir -p $M $R
mount | grep -q " on $M " && { echo "$NOME: $M gia' montato"; exit 1; }
dmesg -c > /dev/null

fsck_hammer2 -f -b "$DEV" > $R/fsck1-$NOME.log 2>&1; r1=$?
if [ $r1 != 0 ]; then
	echo "$NOME: FSCK1 rc=$r1"; tr '\r' '\n' < $R/fsck1-$NOME.log | grep -v -E '^ *[0-9]+ blockref' | tail -15
	exit 1
fi
mount -t hammer2 "$DEV@DATA" $M || { echo "$NOME: MOUNT fallito"; dmesg | tail -10; exit 1; }

tot=0; rotti=0; persi=""
while read -r ok f n h fine; do
	[ "$ok" = OK ] && [ "$fine" = fine ] || continue
	tot=$((tot + 1)); g=${f#/mnt/h2a/}; f=$M/$g
	if [ ! -f "$f" ]; then persi="$persi ${g#crash/}"; continue; fi
	s=$(stat -f %z "$f"); x=$(sha256 -q "$f")
	[ "$s" = "$n" ] && [ "$x" = "$h" ] || { rotti=$((rotti + 1)); echo "$NOME: ROTTO $g byte $s/$n"; }
done
np=$(echo $persi | wc -w | tr -d ' ')
echo "$NOME: FSCK1 rc=0 MOUNT ok MARCATORI attesi=$tot rotti=$rotti mancanti=$np${persi:+ (}$(echo $persi)${persi:+)}"

for p in 1 2; do hammer2 bulkfree $M > $R/bulkfree$p-$NOME.log 2>&1 || echo "$NOME: bulkfree $p rc=$?"; done
dmesg > $R/dmesg-$NOME.log
bf=$(tr -d '\r' < $R/dmesg-$NOME.log | grep -E 'ERR\(0[01]\)->allocated [1-9]|00->11 critical|encountered CRC errors|bulkfree was aborted|panic|corrupt' | head -4)
nb=$(grep -c -E 'ERR\(0[01]\)->allocated' $R/dmesg-$NOME.log)
echo "$NOME: BULKFREE righe ERR=$nb${bf:+ PROBLEMI: $bf}"

mkdir -p $M/d7
for k in 1 2 3 4; do
	cp -R /usr/share/man/man$k $M/d7/ 2>/dev/null; sync; sleep 1
done
umount $M || { echo "$NOME: UMOUNT fallito"; exit 1; }
fsck_hammer2 -f "$DEV" > $R/fsck2-$NOME.log 2>&1; r2=$?
echo "$NOME: FSCK2 -f rc=$r2"
[ $r2 = 0 ] || tr '\r' '\n' < $R/fsck2-$NOME.log | grep -v -E '^ *[0-9]+ blockref' | tail -15
[ $rotti = 0 ] && [ -z "$bf" ] && [ $r2 = 0 ] && echo "$NOME: ESITO pulito" || echo "$NOME: ESITO PROBLEMI"
