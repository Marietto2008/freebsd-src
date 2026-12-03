#!/bin/sh
# crash_carico.sh -- G0 5.2 «crash consistency», DENTRO la VM: il carico di un giro del ciclo dei crash.
# Lancia il rumore in sottofondo (fsx su h2b, copia/cancellazione di alberi su h2a, bulkfree a ciclo sui due
# volumi), poi scrive marcatori su /mnt/h2a/crash/it<giro>/ e per ognuno stampa su stdout UNA riga
#     OK <percorso> <byte> <sha256> fine
# SOLO DOPO che il contenuto e il nome sono sul disco: file temporaneo -> fsync -> rename -> fsync della cartella.
# L'host (crash_loop.sh) legge le righe via ssh: cio' che ha ricevuto prima di bhyvectl --destroy deve
# sopravvivere al crash. Non finisce da solo: lo ferma la distruzione della VM.
# Uso: sh crash_carico.sh <giro>   [claude 23/11/2026]
set -u
G=/root/g0
GIRO=${1:?giro}
D=/mnt/h2a/crash/it$GIRO
mkdir -p "$D" /mnt/h2b/fsx /mnt/h2a/rumore
fsync /mnt/h2a/crash "$D"

# rumore, senza fsync: fsx (scritture, mmap, truncate), un albero copiato e cancellato, bulkfree
daemon -o /dev/null "$G/src/fsx/fsx" -q -S 0 /mnt/h2b/fsx/f
daemon -o /dev/null /bin/sh -c 'while :; do cp -R /usr/share/man /mnt/h2a/rumore/m; rm -rf /mnt/h2a/rumore/m; done'
daemon -o /dev/null /bin/sh -c 'while :; do hammer2 bulkfree /mnt/h2a; hammer2 bulkfree /mnt/h2b; sleep 5; done'

k=0
while :; do
	k=$((k + 1))
	n=$(jot -r 1 1 262144)
	t="$D/.tmp$k"
	f="$D/m$k"
	# meta' dei marcatori incomprimibili, meta' comprimibili (strada della compressione)
	if [ $((k % 2)) = 0 ]; then
		dd if=/dev/random of="$t" bs="$n" count=1 2>/dev/null
	else
		yes "hammer2 crash giro $GIRO marcatore $k" | head -c "$n" > "$t"
	fi
	h=$(sha256 -q "$t")
	fsync "$t"
	mv "$t" "$f"
	fsync "$D"
	echo "OK $f $n $h fine"
	sleep 0.1
done
