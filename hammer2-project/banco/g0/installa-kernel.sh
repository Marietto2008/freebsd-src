#!/bin/sh
# installa-kernel.sh -- dentro la VM di prova: installa /root/kernel.nuovo come kernel di avvio, tenendo il precedente
# come kernel.prima-<data>. Poi la VM va spenta e riavviata dall'host (vm.sh).
set -eu
[ -f /root/kernel.nuovo ] || { echo "manca /root/kernel.nuovo"; exit 1; }
K=/boot/kernel
TS=$(date +%Y%m%d-%H%M%S)
cp "$K/kernel" "$K/kernel.prima-$TS"
install -m 555 /root/kernel.nuovo "$K/kernel"
sha256 -q "$K/kernel"
echo "installato; precedente in $K/kernel.prima-$TS"
