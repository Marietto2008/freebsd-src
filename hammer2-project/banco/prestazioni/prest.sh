#!/bin/sh
# prest.sh -- confronto HAMMER2/UFS/ZFS (registri/prestazioni-20261203/PIANO-PRESTAZIONI.md), dentro la VM:
# un giro di tutte le prove P1-P8 su un filesystem appena creato.
#
#   sh prest.sh <h2|ufs|zfs> <giro>
#
# Dischi: vtbd1 = HAMMER2, vtbd2 = UFS, vtbd3 = ZFS (immagini dedicate alle prove: vengono riformattate a ogni giro).
# Uscite in /root/prest/<giro>-<fs>/: i json di fio, i tempi (tempi.txt: "<prova> <secondi> [extra]").
# Serve /root/prest/ports.tar (albero dei port, creato una volta da `sh prest.sh tar`).   [claude 03/12/2026]
set -eu
FS=${1:?fs}; G=${2:-}
O=/root/prest	# non /var: sulla radice della VM /var da ENOSPC dopo la modalita di emergenza (03/12)
M=/mnt/prova
T=$O/ports.tar
ora() { /root/v4 ora; }	# CLOCK_MONOTONIC in ns
secs() { echo "$1 $2" | awk '{printf "%.2f", ($2 - $1) / 1e9}'; }

if [ "$FS" = tar ]; then
	[ -f "$T" ] || tar -cf "$T" -C /usr ports
	ls -l "$T"; exit 0
fi
[ -n "$G" ] || { echo "manca il giro"; exit 2; }
R=$O/$G-$FS
mkdir -p "$R" "$M"
: > "$R/tempi.txt"
rec() { echo "$*" >> "$R/tempi.txt"; echo "$FS giro $G: $*"; }

crea() {
	case $FS in
	h2)
		gpart destroy -F vtbd1 > /dev/null 2>&1 || true
		gpart create -s gpt vtbd1 > /dev/null; gpart add -t dragonfly-hammer2 vtbd1 > /dev/null
		newfs_hammer2 -L DATA /dev/vtbd1p1 > /dev/null
		mount -t hammer2 -o noatime /dev/vtbd1p1@DATA "$M" ;;
	ufs)
		gpart destroy -F vtbd2 > /dev/null 2>&1 || true
		gpart create -s gpt vtbd2 > /dev/null; gpart add -t freebsd-ufs vtbd2 > /dev/null
		newfs -U /dev/vtbd2p1 > /dev/null
		mount -o noatime /dev/vtbd2p1 "$M" ;;
	zfs)
		kldstat -q -m zfs || kldload zfs
		zpool destroy prova > /dev/null 2>&1 || true
		gpart destroy -F vtbd3 > /dev/null 2>&1 || true
		zpool create -f -O atime=off -m "$M" prova /dev/vtbd3 ;;
	esac
}
rimonta() {	# svuota le cache del filesystem
	case $FS in
	h2) umount "$M"; mount -t hammer2 -o noatime /dev/vtbd1p1@DATA "$M" ;;
	ufs) umount "$M"; mount -o noatime /dev/vtbd2p1 "$M" ;;
	zfs) zpool export prova; zpool import prova ;;
	esac
}
usato() { df -k "$M" | tail -1 | awk '{print $3}'; }
snapshot() {
	case $FS in
	h2) hammer2 snapshot "$M" DATA.s1 > /dev/null ;;
	ufs) mksnap_ffs "$M/.snap/s1" ;;
	zfs) zfs snapshot prova@s1 ;;
	esac
}
F="/root/prest/fio-3.43/fio --output-format=json --ioengine=psync --refill_buffers --randrepeat=0"

crea
rec "fs $(mount | grep " $M " | cut -c1-80)"
$F --name=p1 --filename=$M/f6g --rw=write --bs=1m --size=6g --end_fsync=1 > "$R/p1.json"
rimonta
$F --name=p2 --filename=$M/f6g --rw=read --bs=1m --size=6g > "$R/p2.json"
rimonta
$F --name=p3 --filename=$M/f6g --rw=randread --bs=4k --size=6g --time_based --runtime=60 > "$R/p3.json"
rimonta
$F --name=p4 --filename=$M/f6g --rw=randread --bs=4k --size=6g --time_based --runtime=60 --numjobs=4 \
    --group_reporting > "$R/p4.json"
$F --name=p5 --filename=$M/f1g --rw=randwrite --bs=4k --size=1g --fsync=1 --time_based --runtime=60 > "$R/p5.json"
$F --name=p6 --filename=$M/f6g --rw=randwrite --bs=64k --size=6g --time_based --runtime=60 --end_fsync=1 \
    > "$R/p6.json"
# P7: metadati
mkdir "$M/meta"
for f in crea stat elenca leggi cancella; do
	[ $f = crea ] || [ $f = cancella ] || rimonta
	if [ $f = crea ]; then r=$(/root/meta crea "$M/meta" 1000 100 4096); else r=$(/root/meta $f "$M/meta"); fi
	rec "p7-$r"
done
# P8: albero dei port
mkdir "$M/p"; sync
u0=$(usato); t0=$(ora); tar -xf "$T" -C "$M/p"; sync; t1=$(ora); u1=$(usato)
rec "p8-estrai $(secs $t0 $t1) occupati_KiB $((u1 - u0)) tar_KiB $(( $(stat -f %z "$T") / 1024 ))"
rimonta
t0=$(ora); n=$(find "$M/p" | wc -l); t1=$(ora); rec "p8-find $(secs $t0 $t1) voci $n"
rimonta
t0=$(ora); tar -cf - -C "$M/p" . | cat > /dev/null; t1=$(ora); rec "p8-rilettura $(secs $t0 $t1)"
t0=$(ora); snapshot; t1=$(ora); rec "p8-snapshot $(secs $t0 $t1)"
# fine giro: smonta (il giro dopo riformatta)
case $FS in zfs) zpool destroy prova ;; *) umount "$M" ;; esac
rec "fine"
