#!/bin/sh
# prepara_p4.sh DISCO TAR LOADER KDIR -- P4 S5, dentro la VM h2prova: il disco di G4 su DISCO (un'immagine di prova,
# mai un disco vero; rifiuta un disco con una tabella delle partizioni): GPT con p1 efi (FAT32, LOADER come
# EFI/BOOT/BOOTX64.EFI) e p2 dragonfly-hammer2 (PFS ROOT, default LZ4 + xxhash64) con il world del TAR e il kernel
# della cartella KDIR (/boot/kernel.kNN della VM). Come vuole D8 la radice non ha la riga "/" in fstab e loader.conf
# non ha vfs.root.mountfrom: li ricava il loader.   [claude 30/11/2026]
set -eu
D=${1:?disco}; T=${2:?tar}; L=${3:?loader.efi}; K=${4:?cartella del kernel}
[ -c "/dev/$D" ] || { echo "manca /dev/$D"; exit 1; }
[ -f "$T" ] && [ -f "$L" ] && [ -f "$K/kernel" ] || { echo "manca $T, $L o $K/kernel"; exit 1; }
if gpart show "$D" > /dev/null 2>&1; then echo "$D ha gia' una tabella delle partizioni: non lo tocco"; exit 1; fi
gpart create -s gpt "$D"
gpart add -t efi -s 260m -a 1m "$D"
gpart add -t dragonfly-hammer2 -a 1m "$D"
gpart show "$D"
newfs_msdos -F 32 -c 1 "/dev/${D}p1" > /dev/null
mkdir -p /mnt/esp /mnt/r
mount -t msdosfs "/dev/${D}p1" /mnt/esp
mkdir -p /mnt/esp/EFI/BOOT /mnt/esp/efi/freebsd
cp "$L" /mnt/esp/EFI/BOOT/BOOTX64.EFI
umount /mnt/esp
newfs_hammer2 -L ROOT "/dev/${D}p2"
mount -t hammer2 "/dev/${D}p2@ROOT" /mnt/r
tar -C /mnt/r -xpf "$T"
cp "$K"/* /mnt/r/boot/kernel/
cp "$L" /mnt/r/boot/loader.efi
printf '# Radice HAMMER2: niente riga "/" (D8), vfs.root.mountfrom lo ricava il loader dal currdev.\n' > /mnt/r/etc/fstab
grep -v '^vfs.root.mountfrom=' /mnt/r/boot/loader.conf > /mnt/r/boot/loader.conf.nuovo
mv /mnt/r/boot/loader.conf.nuovo /mnt/r/boot/loader.conf
echo "--- loader.conf:"; cat /mnt/r/boot/loader.conf
echo "--- kernel: $(strings /mnt/r/boot/kernel/kernel | grep -m1 'hammer2-root-')"
echo "--- metodi: $(hammer2 -s /mnt/r stat /mnt/r | tail -1)"
sync
umount /mnt/r
fsck_hammer2 "/dev/${D}p2" > /root/fsck-p4.txt 2>&1 && echo "fsck_hammer2 rc=0" || echo "fsck_hammer2 rc=$?"
