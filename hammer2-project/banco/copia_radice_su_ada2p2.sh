#!/bin/sh
# copia_radice_su_ada2p2.sh -- prove G0 da 24 ore sul kernel #19: copia la radice UFS della VM di prova dal G-DRIVE
# (da0p2, ponte USB che il 26/11 ha restituito una lettura corta senza errore) all'SSD ada2p2, a VM spenta.
# Due letture separate dell'originale (dd + sha256) e una della copia: valida solo se i tre sha coincidono.
# Crea anche i due volumi di prova NUOVI (sparsi): g0a 16 GB, g0b 32 GB.  [claude 26/11/2026]
set -eu
S=/mnt/da0p2/Backup/vm/hammer2-immagini/ufs-HAMMER2-20261122-053725.img
D=/mnt/ada2p2/hammer2-prove
[ -f "$S" ] || { echo "manca $S"; exit 1; }
[ -d "$D" ] || { echo "manca $D"; exit 1; }
[ -e /dev/vmm/h2prova ] && { echo "h2prova e' accesa: niente copia"; exit 1; }
for f in ufs-HAMMER2-20261122-053725.img disco-h2-g0a.img disco-h2-g0b.img; do
	[ -s "$D/$f" ] && { echo "esiste gia' (non vuoto) $D/$f"; exit 1; }
done
c0=$(/usr/bin/grep -c 'CCB request completed' /var/log/messages || true)
dd if="$S" of="$D/ufs-HAMMER2-20261122-053725.img" bs=1m conv=sparse status=none
a=$(sha256 -q "$S"); b=$(sha256 -q "$S"); c=$(sha256 -q "$D/ufs-HAMMER2-20261122-053725.img")
c1=$(/usr/bin/grep -c 'CCB request completed' /var/log/messages || true)
echo "originale 1 $a"; echo "originale 2 $b"; echo "copia      $c"; echo "CCB error durante la copia: $((c1 - c0))"
[ "$a" = "$b" ] && [ "$b" = "$c" ] || { echo "SHA DIVERSI: copia NON valida"; exit 1; }
truncate -s 16g "$D/disco-h2-g0a.img"
truncate -s 32g "$D/disco-h2-g0b.img"
ls -lsh "$D"
echo "pronta"
