#!/bin/sh
# disco-k38.sh -- V4 ripetuta col kernel corretto: copia la cartella di appoggio del disco di V4 (kernel #36) in una
# nuova, ci mette il kernel appena costruito in obj/ (aggiornando size e time nel METALOG) e rifa' makefs/mkimg con
# DIM (default 200g: 65 snapshot della prima corsa avevano riempito 45 dei 64 GB).   [claude 03/12/2026]
set -eu
H=/mnt/linuxulator2/vm/hammer2
A=$H/prove-makefs/disco-20261203-133816
N=$H/prove-makefs/disco-v4-k38
K=$H/obj/mnt/linuxulator2/vm/hammer2/src/amd64.amd64/sys/HAMMER2/kernel
[ -e "$N" ] && { echo "esiste gia': $N"; exit 1; }
mkdir -p "$N/esp/EFI/BOOT"
cp -Rp "$A/radice" "$N/radice"
cp "$A/registro.txt" "$N/registro.txt"
cp "$K" "$N/radice/boot/kernel/kernel"
sz=$(stat -f %z "$K"); tm=$(stat -f %m "$K")
sed -i '' "s|^\(\./boot/kernel/kernel type=file uname=root gname=wheel mode=0444\) size=[0-9]* time=[0-9.]*|\1 size=$sz time=$tm.0|" "$N/radice/METALOG"
grep -E '^\./boot/kernel/kernel ' "$N/radice/METALOG"
strings "$N/radice/boot/kernel/kernel" | grep -m1 '^FreeBSD 16'
DIM=${DIM:-200g} sh "$H/banco/p6/disco_makefs.sh" "$N"
