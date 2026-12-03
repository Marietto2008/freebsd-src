#!/bin/sh
# installa_p5.sh -- dentro la VM h2uefi (radice HAMMER2 di prova): installa hammer2be e i file Lua del loader copiati
# in /root, e monta l'ESP su /boot/efi (riga in fstab, come bsdinstall).   [claude 01/12/2026]
set -eu
install -m 555 /root/hammer2be /sbin/hammer2be
install -m 444 /root/core.lua /root/menu.lua /boot/lua/
grep -q '/boot/efi' /etc/fstab || printf '/dev/vtbd0p1\t/boot/efi\tmsdosfs\trw\t2\t2\n' >> /etc/fstab
mkdir -p /boot/efi
mount | grep -q ' /boot/efi ' || mount /boot/efi
cat /etc/fstab
mount -p
