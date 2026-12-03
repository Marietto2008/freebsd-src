#!/bin/sh
# elenco_kernel.sh DISCO USCITA -- dentro la VM: monta DISCO@DATA (appena montato: niente cache della scrittura) e
# scrive in USCITA l'elenco nel formato di «h2read walk», poi smonta.   [claude 30/11/2026]
set -eu
D=${1:?disco}; U=${2:?uscita}
mkdir -p /mnt/rif
mount -t hammer2 -o ro "/dev/$D@DATA" /mnt/rif
cd /mnt/rif
find . -mindepth 1 | sed 's,^\.,,' | sort | while IFS= read -r f; do
	if [ -L ".$f" ]; then echo "L $(readlink ".$f") $f"
	elif [ -d ".$f" ]; then echo "D $f"
	elif [ -f ".$f" ]; then echo "F $(sha256 -q ".$f") $(stat -f %z ".$f") $f"
	else echo "O ? $f"; fi
done > "$U"
cd /
umount /mnt/rif
wc -l < "$U"
