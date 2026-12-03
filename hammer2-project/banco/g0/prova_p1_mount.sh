#!/bin/sh
# prova_p1_mount.sh -- P1, dentro la VM di prova: interfaccia di montaggio di hammer2 (D3) col kernel nuovo.
# A1-A6 di registri/p1-20261129/PREVISIONI.txt. Tocca solo /mnt/h2a, /mnt/h2b e una copia di /etc/fstab.
set -u
say() { echo "P1: $*"; }
smonta() { for m in /mnt/h2a /mnt/h2b; do mount | grep -q " on $m " && umount $m; done; }
nome() { mount -p | awk -v m="$1" '$2 == m {print $1}'; }
quanti() { mount | grep -c " on $1 "; }
say "kernel $(uname -v | awk '{print $3, $4}')"
smonta; mkdir -p /mnt/h2a /mnt/h2b

# A1: senza @ -> @DATA nel nome registrato
mount -t hammer2 /dev/vtbd1 /mnt/h2a && say "A1 mount senza @: ok, nome=$(nome /mnt/h2a)" || say "A1 mount senza @: FALLITO rc=$?"
# A2: con @DATA
mount -t hammer2 /dev/vtbd2@DATA /mnt/h2b && say "A2 mount con @DATA: ok, nome=$(nome /mnt/h2b)" || say "A2 FALLITO rc=$?"
smonta

# A3: il vecchio mount_hammer2 passa "hflags"
if [ -x /sbin/mount_hammer2 ]; then
	out=$(/sbin/mount_hammer2 /dev/vtbd1@DATA /mnt/h2a 2>&1); rc=$?
	say "A3 vecchio mount_hammer2: rc=$rc [$out]"; smonta
else
	say "A3 /sbin/mount_hammer2 assente"
fi

# A4/A5: mount -a con fstab di prova (copia di /etc/fstab + una riga)
cp /etc/fstab /tmp/fstab.p1
for spec in /dev/vtbd1@DATA /dev/vtbd1; do
	smonta
	{ cat /tmp/fstab.p1; printf '%s\t/mnt/h2a\thammer2\trw\t0\t0\n' "$spec"; } > /tmp/fstab.prova
	r1=$(mount -a -F /tmp/fstab.prova 2>&1); c1=$(quanti /mnt/h2a)
	r2=$(mount -a -F /tmp/fstab.prova 2>&1); rc2=$?; c2=$(quanti /mnt/h2a)
	say "A4/A5 fstab '$spec': dopo il 1o mount -a montaggi=$c1 [$r1]; dopo il 2o montaggi=$c2 rc=$rc2 [$r2]"
done
smonta

# A6: spec piu' lunga di MNAMELEN (1024)
lungo=/dev/$(printf '%01100d' 0)@DATA
out=$(mount -t hammer2 "$lungo" /mnt/h2a 2>&1); say "A6 spec di ${#lungo} caratteri: rc=$? [$(echo "$out" | cut -c1-80)...]"
smonta
dmesg | grep -iE 'unknown|hammer2.*(error|fail)' | tail -5 | sed 's/^/P1: dmesg /'
