#!/bin/sh
# riproduci_bufspace2.sh -- variante piu' stretta di riproduci_bufspace.sh (stessa VM con kern.nbuf=2048):
# <scrittori> processi scrivono file da 256 MB con blocchi da 64 KB di dati casuali (niente blocchi a zero ne'
# compressione) su /mnt/h2a (buffer logici da 64 KB pieni,
# come i file grandi di /usr/lib nella prova del panic), mentre un altro copia /usr/lib in ciclo; per <minuti>.
# Registro ogni 5 s in /root/g0/bufspace2-<data>.log.  Uso: sh riproduci_bufspace2.sh [minuti] [scrittori]
# [claude 26/11/2026]
set -u
MIN=${1:-20}
NS=${2:-4}
G=/root/g0
L=$G/bufspace2-$(date +%Y%m%d-%H%M%S).log
mount | grep -q ' on /mnt/h2a ' || { echo "manca /mnt/h2a"; exit 1; }
echo "nbuf $(sysctl -n kern.nbuf) maxbufspace $(sysctl -n vfs.maxbufspace) hibufspace $(sysctl -n vfs.hibufspace) hidirtybuffers $(sysctl -n vfs.hidirtybuffers) scrittori $NS" | tee $L
fine=$(( $(date +%s) + MIN * 60 ))
(
	while [ $(date +%s) -lt $fine ]; do
		echo "$(date +%T) bufspace $(sysctl -n vfs.bufspace) dirty $(sysctl -n vfs.numdirtybuffers) running $(sysctl -n vfs.runningbufspace) bufdaemon $(ps -axo wchan,comm | awk '$2 == "bufdaemon" {print $1}' | head -1)"
		sleep 5
	done
) >> $L &
mkdir -p /mnt/h2a/big
for s in $(jot $NS); do
	(
		k=0
		while [ $(date +%s) -lt $fine ]; do
			k=$((k + 1))
			dd if=/dev/random of=/mnt/h2a/big/s$s bs=64k count=4096 2>/dev/null || echo "$(date +%T) dd s$s rc=$?" >> $L
			echo "$(date +%T) scrittore $s file $k" >> $L
		done
	) &
done
(
	i=0
	while [ $(date +%s) -lt $fine ]; do
		i=$((i + 1))
		cp -R /usr/lib /mnt/h2a/lib$i 2>/dev/null || echo "$(date +%T) cp $i rc=$?" >> $L
		[ $i -gt 1 ] && rm -rf /mnt/h2a/lib$((i - 1))
		echo "$(date +%T) copia $i" >> $L
	done
) &
wait
echo "FINE registro $L"
