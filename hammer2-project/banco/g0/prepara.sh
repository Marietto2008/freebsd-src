#!/bin/sh
# prepara.sh -- G0, dentro la VM di prova: compila fsx e stress2 (sorgenti copiati in /root/g0/src), crea i volumi
# HAMMER2 sui dischi vtbd1 (pjdfstest, fsx) e vtbd2 (stress2) e li monta su /mnt/h2a e /mnt/h2b.
# Ricrea i volumi solo con NUOVI=1 (cancella i dati dei dischi di prova).
set -eu
G=/root/g0
cd "$G/src/fsx" && make -s >/dev/null && echo "fsx: $(ls -la fsx | awk '{print $5}') byte"
# stress2 chiede un utente non root (tools/setup.sh legge il nome dallo standard input)
id stress2 >/dev/null 2>&1 || pw useradd stress2 -m -s /bin/sh -c "utente di prova di stress2"
cd "$G/src/stress2"
echo stress2 | make -s > "$G/stress2-make.log" 2>&1 || { tail -20 "$G/stress2-make.log"; echo "stress2: make FALLITO"; exit 1; }
echo "stress2: compilato, utente di prova: $(grep ^testuser /tmp/stress2.d/$(hostname))"
for c in a:vtbd1 b:vtbd2; do
	m=/mnt/h2${c%%:*}; d=/dev/${c#*:}
	[ -c "$d" ] || { echo "manca $d"; exit 1; }
	mkdir -p "$m"
	if [ "${NUOVI:-0}" = 1 ]; then
		newfs_hammer2 "$d" > "$G/newfs-${c#*:}.txt" 2>&1 && echo "newfs_hammer2 $d: ok"
	fi
	mount | grep -q " on $m " || mount -t hammer2 "$d@DATA" "$m"
	echo "$(mount | grep " on $m ")"
done
