#!/bin/sh
# d7_copia.sh -- prova D7 (zone di riserva): copia le immagini dei volumi di prova, a VM spenta, dal disco da0p2
# al dataset ZFS (dove le copie per zona si fanno col block cloning), e confronta gli sha256.
set -eu
S=/mnt/da0p2/Backup/vm/hammer2-immagini
Z=/mnt/linuxulator2/vm/hammer2/zone-d7
[ -d "$S" ] || { echo "manca $S"; exit 1; }
[ -e /dev/vmm/h2prova ] && { echo "h2prova e' accesa: niente copia"; exit 1; }
mkdir -p "$Z"
for f in disco-h2-g0a disco-h2-g0b; do
	[ -e "$Z/$f-dopo5500.img" ] && { echo "esiste gia' $Z/$f-dopo5500.img"; exit 1; }
	dd if="$S/$f.img" of="$Z/$f-dopo5500.img" bs=1m conv=sparse status=none
	a=$(sha256 -q "$S/$f.img"); b=$(sha256 -q "$Z/$f-dopo5500.img")
	if [ "$a" = "$b" ]; then echo "$f UGUALI $a"; else echo "$f DIVERSI $a $b"; exit 1; fi
done
chmod 444 "$Z"/*-dopo5500.img
ls -lsh "$Z"
