#!/bin/sh
# prova_g3b_rescue_md.sh -- G3 R4, dentro la VM: /rescue/fsck_hammer2 -p su un volume md(4) con le copie dell'intestazione
# tutte guastate deve dare 8 (non 1); sul volume buono 0. Usa /var/g3/v.buono di prova_g3_fsck.sh. Righe «R4: ...».
set -u
cp /var/g3/v.buono /var/g3/v.rotto
printf 'X' | dd of=/var/g3/v.rotto bs=1 seek=300 conv=notrunc 2>/dev/null
printf 'X' | dd of=/var/g3/v.rotto bs=1 seek=$((2147483648 + 300)) conv=notrunc 2>/dev/null
for f in v.buono v.rotto; do
	u=$(mdconfig -a -t vnode -f "/var/g3/$f")
	case "$u" in md[0-9]*) ;; *) echo "R4: mdconfig fallito per $f"; continue ;; esac
	out=$(/rescue/fsck_hammer2 -p "/dev/$u@DATA" 2>&1); rc=$?
	echo "R4: /rescue/fsck_hammer2 -p su $f -> rc=$rc [$(echo "$out" | tail -1)]"
	mdconfig -d -u "${u#md}"
done
