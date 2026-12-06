#!/bin/sh
# prepara_geli.sh -- da eseguire DENTRO la VM h2uefi avviata da prova-*/ibrido.img con DISCO2=geli-dati.img (vtbd1)
# e DISCO3=geli-radice.img (vtbd2), entrambi vuoti:
#   vtbd1 = disco di dati con una partizione GELI -g (nessun filesystem): il loader NON deve chiederne la passphrase
#           quando avvia un altro disco;
#   vtbd2 = copia del disco ibrido con la radice dentro GELI -g, come l'Hitachi (p1 ESP, p2 freebsd-boot, p3 GELI).
# Passphrase h2-prova-geli per entrambi.   [claude 06/12/2026]
set -eu
[ "$(sysctl -n kern.hostname)" != "" ] || exit 1
for d in vtbd1 vtbd2; do
	gpart show "$d" >/dev/null 2>&1 && { echo "$d ha gia' una tabella: non tocco niente"; exit 1; }
done
PW=/tmp/pw-prova
printf 'h2-prova-geli\n' > "$PW"
echo "== vtbd1: dati GELI"
gpart create -s gpt vtbd1
gpart add -t freebsd-ufs -l gelidati0 vtbd1
geli init -g -s 4096 -J "$PW" vtbd1p1
echo "== vtbd2: radice GELI ibrida"
gpart create -s gpt vtbd2
gpart add -t efi -s 260m -l gefiboot0 vtbd2
gpart add -t freebsd-boot -s 512k -l ggptboot0 vtbd2
gpart add -t dragonfly-hammer2 -l gh2root0 vtbd2
dd if=/dev/vtbd0p1 of=/dev/vtbd2p1 bs=1m
gpart bootcode -b /boot/pmbr -p /boot/gpthammer2boot -i 2 vtbd2
geli init -g -s 4096 -J "$PW" vtbd2p3
geli attach -j "$PW" vtbd2p3
newfs_hammer2 -L ROOT /dev/vtbd2p3.eli
mount -t hammer2 /dev/vtbd2p3.eli@ROOT /mnt
( cd / && tar -cf - --one-file-system . ) | ( cd /mnt && tar -xpf - )
mkdir -p /mnt/dev /mnt/tmp
chmod 1777 /mnt/tmp
sysrc -f /mnt/etc/rc.conf hostname=h2geli
echo "radice GELI di prova $(date)" > /mnt/root/radice-geli
sync
umount /mnt
geli detach vtbd2p3.eli
printf "" >| "$PW"
gpart show vtbd1 vtbd2
geli dump vtbd1p1 | grep -i flags
geli dump vtbd2p3 | grep -i flags
echo PREPARAZIONE-FINITA
