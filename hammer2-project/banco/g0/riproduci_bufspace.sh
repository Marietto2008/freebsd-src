#!/bin/sh
# riproduci_bufspace.sh -- DENTRO la VM (avviata con LENV=kern.nbuf=2048: un solo dominio di buffer da ~32 MB):
# copia /usr/share su /mnt/h2a in ciclo (e cancella la copia precedente) per <minuti>, e ogni 5 s registra
# bufspace, buffer sporchi e lo stato del bufdaemon in /root/g0/bufspace-<data>.log.
# Lo stallo del 26/11 (bufdaemon fermo in hammer2_strategy -> getblkx -> bufspace_wait) si vede come copia che non
# avanza e, dopo 180 s, panic di deadlkres.  Uso: sh riproduci_bufspace.sh [minuti]   [claude 26/11/2026]
set -u
MIN=${1:-20}
G=/root/g0
L=$G/bufspace-$(date +%Y%m%d-%H%M%S).log
mount | grep -q ' on /mnt/h2a ' || { echo "manca /mnt/h2a"; exit 1; }
echo "nbuf $(sysctl -n kern.nbuf) maxbufspace $(sysctl -n vfs.maxbufspace) hibufspace $(sysctl -n vfs.hibufspace) hidirtybuffers $(sysctl -n vfs.hidirtybuffers)" | tee $L
(
	while :; do
		echo "$(date +%T) bufspace $(sysctl -n vfs.bufspace) dirty $(sysctl -n vfs.numdirtybuffers) bufdaemon $(ps -axo wchan,comm | awk '$2 == "bufdaemon" {print $1}' | head -1)"
		sleep 5
	done
) >> $L &
spia=$!
fine=$(( $(date +%s) + MIN * 60 ))
i=0
while [ $(date +%s) -lt $fine ]; do
	i=$((i + 1))
	cp -R /usr/share /mnt/h2a/rip$i || echo "cp $i rc=$?"
	[ $i -gt 1 ] && rm -rf /mnt/h2a/rip$((i - 1))
	echo "$(date +%T) giro $i fatto" >> $L
done
kill $spia
echo "FINE giri=$i registro $L"
