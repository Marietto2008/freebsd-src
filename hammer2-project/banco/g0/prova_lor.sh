#!/bin/sh
# prova_lor.sh -- G0, dentro la VM di prova: carico breve ma vario sui due volumi HAMMER2 (fsx, copia e
# cancellazione di alberi grandi, bulkfree, smontaggio), poi elenca le inversioni di ordine (LOR) che WITNESS ha
# segnalato, per coppia di classi. Serve a verificare le correzioni dei LOR senza aspettare le 24 ore.
# I volumi devono esistere gia' (prepara.sh). Uso: sh prova_lor.sh [operazioni-fsx]   [claude 23/11/2026]
set -u
G=/root/g0
OPS=${1:-200000}
dmesg -c >/dev/null
for c in a:vtbd1 b:vtbd2; do
	m="/mnt/h2${c%%:*}"; d="/dev/${c#*:}"
	[ -n "$m" ] && [ -d "$m" ] || { echo "manca $m"; exit 1; }
	mount | grep -q " on $m " || mount -t hammer2 "$d@DATA" "$m" || { echo "mount fallito $m"; exit 1; }
done
mkdir -p /mnt/h2a/fsx
echo "== fsx $OPS operazioni"
"$G/src/fsx/fsx" -q -N "$OPS" -S 7 /mnt/h2a/fsx/f 2>&1 | tail -2
echo "== alberi"
for t in share lib; do
	cp -R "/usr/$t" "/mnt/h2b/$t" && echo "copiato /usr/$t"
done
sync
hammer2 bulkfree /mnt/h2b >/dev/null 2>&1 && echo "bulkfree ok"
for t in share lib; do
	[ -d "/mnt/h2b/$t" ] && chflags -R noschg "/mnt/h2b/$t" && find "/mnt/h2b/$t" -delete && echo "cancellato $t"
done
hammer2 bulkfree /mnt/h2b >/dev/null 2>&1 && echo "bulkfree ok"
for m in /mnt/h2a /mnt/h2b; do umount "$m" && echo "smontato $m" || echo "UMOUNT FALLITO $m"; done
echo "== LOR: $(dmesg | grep -c 'lock order reversal')"
dmesg | grep -A2 'lock order reversal' | grep -E '1st|2nd|3rd' | sed -E 's/0x[0-9a-f]+ //; s/ @ .*//' | paste - - | sort | uniq -c
echo "== doppioni della stessa classe: $(dmesg | grep -c 'acquiring duplicate lock')"
dmesg | grep -A1 'acquiring duplicate lock' | grep -o '"[^"]*"' | sort | uniq -c
