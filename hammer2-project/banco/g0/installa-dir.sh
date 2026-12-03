#!/bin/sh
# installa-dir.sh NOME -- dentro la VM di prova: scompatta /root/NOME.tar in /boot/NOME (un kernel con i suoi
# moduli, es. kernel.kasan), senza toccare /boot/kernel. Il kernel si avvia una volta sola con  nextboot -k NOME.
set -eu
N=${1:?nome}
[ -f "/root/$N.tar" ] || { echo "manca /root/$N.tar"; exit 1; }
case "$N" in kernel) echo "rifiuto: /boot/kernel non si tocca da qui"; exit 1 ;; esac
[ -e "/boot/$N" ] && mv "/boot/$N" "/boot/$N.prima-$(date +%Y%m%d-%H%M%S)"
tar -C /boot -xf "/root/$N.tar"
ls /boot/$N | wc -l
sha256 -q "/boot/$N/kernel"
df -h /boot | tail -1
