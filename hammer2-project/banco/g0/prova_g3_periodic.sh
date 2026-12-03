#!/bin/sh
# prova_g3_periodic.sh -- G3 C5, dentro la VM: 2 GiB scritti (dati casuali, niente compressione) e poi svuotati con >|
# (il hook vieta le cancellazioni; i blocchi liberati sono gli stessi), poi due esecuzioni di 160.clean-hammer2;
# df dopo ogni passo. Righe «C5: ...». File in /var/c5.
set -u
say() { echo "C5: $*"; }
usato() { df -k / | awk 'NR==2 {print $3}'; }
D=/var/c5; mkdir -p $D
say "0 inizio: usato $(usato) KiB"
dd if=/dev/random of=$D/grande bs=1m count=2048 2>/dev/null; sync; sleep 6
say "1 dopo 2 GiB scritti: usato $(usato) KiB"
: >| $D/grande; sync; sleep 6
say "2 dopo lo svuotamento: usato $(usato) KiB"
for g in 1 2; do
	t0=$(date +%s); out=$(sh /etc/periodic/daily/160.clean-hammer2 2>&1); rc=$?; sync; sleep 3
	say "3.$g dopo 160.clean-hammer2 n.$g (rc $rc, $(( $(date +%s) - t0 )) s): usato $(usato) KiB"
	echo "$out" | sed 's/^/C5-out: /'
done
