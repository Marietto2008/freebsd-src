#!/bin/sh
# prova_g3_fsck.sh -- G3 C3, dentro la VM: i codici d'uscita del controllo di hammer2 ATTRAVERSO fsck(8), con un fstab
# di prova (fsck -c) e un volume su md(4) (file in /var/g3, mai dischi veri). Righe «G3: ...».
set -u
say() { echo "G3: $*"; }
D=/var/g3; mkdir -p $D
truncate -s 3g $D/v.img; u=$(mdconfig -a -t vnode -f $D/v.img)
newfs_hammer2 -L DATA /dev/$u > $D/newfs.txt 2>&1
printf '/dev/%s@DATA\t/mnt/g3\thammer2\trw,noauto\t0\t2\n' $u > $D/fstab
cp $D/v.img $D/v.buono
scrivi_fstab() { printf "/dev/%s@DATA\t/mnt/g3\thammer2\t%s\t0\t2\n" $u "${OPZ:-rw,noauto}" > $D/fstab; }
prova() {	# prova <descrizione> <argomenti di fsck>
	d=$1; shift; scrivi_fstab
	out=$(fsck "$@" -c $D/fstab 2>&1); rc=$?
	say "$d: fsck $* -> rc=$rc [$(echo "$out" | grep -v '^checkvolu' | tr '\n' ' ' | cut -c1-160)]"
}
prova "C3a intestazioni buone" -p
OPZ=rw prova "C3b -F, fstab senza noauto (rimanda al background?)" -F -p
mdconfig -d -u ${u#md}
# una copia guastata (zona 0): deve riuscire e segnalarla
printf 'X' | dd of=$D/v.img bs=1 seek=300 conv=notrunc 2>/dev/null
u=$(mdconfig -a -t vnode -f $D/v.img ); prova "C3c guastata la zona 0" -p
mdconfig -d -u ${u#md}
# tutte le copie guastate (zone 0 e 1 di un volume da 3 GiB): rc 8
printf 'X' | dd of=$D/v.img bs=1 seek=$((2147483648 + 300)) conv=notrunc 2>/dev/null
u=$(mdconfig -a -t vnode -f $D/v.img ); prova "C3d tutte le copie guastate" -p
prova "C3e fsck -f -p (anche la scansione completa) sulle copie guastate" -f -p
mdconfig -d -u ${u#md}
cp $D/v.buono $D/v.img
u=$(mdconfig -a -t vnode -f $D/v.img ); prova "C3f fsck -f -p sul volume buono (scansione completa)" -f -p
mdconfig -d -u ${u#md}
