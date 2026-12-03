#!/bin/sh
# imposta-kernel.sh NOME -- dentro la VM di prova: rende /boot/NOME il kernel d'avvio predefinito (riga kernel= in
# /boot/loader.conf), per le prove che riavviano la VM molte volte (ciclo dei crash). «imposta-kernel.sh kernel»
# rimette quello normale. Stampa il valore prima e dopo.
set -eu
N=${1:?nome}
[ -f "/boot/$N/kernel" ] || { echo "manca /boot/$N/kernel"; exit 1; }
echo "prima: $(sysrc -f /boot/loader.conf -n kernel 2>/dev/null || echo '(non impostato)')"
if [ "$N" = kernel ]; then sysrc -f /boot/loader.conf -x kernel 2>/dev/null || true
else sysrc -f /boot/loader.conf kernel="$N" > /dev/null; fi
sync
echo "dopo: $(sysrc -f /boot/loader.conf -n kernel 2>/dev/null || echo '(non impostato)')"
