#!/bin/sh
# makefs_collega.sh -- P6 (b) tappa 2: dopo makefs_compila.sh compila lo strato h2u e i sorgenti di newfs_hammer2,
# genera gli stub delle funzioni del kernel ancora da scrivere e collega il programma di prova h2u_prova.
# Uscita: obj-host/makefs-h2/h2u_prova, e l'elenco degli stub in stub.txt.   [claude 01/12/2026]
set -e
S=/mnt/linuxulator2/vm/hammer2/src
O=/mnt/linuxulator2/vm/hammer2/obj-host/makefs-h2${SAN:+-san}
# SAN=1: tutto con ASan+UBSan, in obj-host/makefs-h2-san (dopo makefs_compila.sh SAN=1)
SANF=${SAN:+-fsanitize=address,undefined -fno-omit-frame-pointer}
B=/mnt/linuxulator2/vm/hammer2/banco/p6
H=$S/usr.sbin/makefs/hammer2
KCFLAGS="$SANF -g -O0 -Wall -Werror=implicit-function-declaration -Wno-pointer-sign -Wno-address-of-packed-member \
 -DINVARIANTS -D_KVM_VNODE -D_WANT_MOUNT -D_WANT_UCRED -I$O/include -I$O -I$H -I$S/sys -I$S/sys/fs/hammer2 -include h2u_kern.h"
cd $O
sh $H/h2u_genfuncs.sh $S/sys > h2u_kfuncs.c
cc -c -o h2u_kfuncs.o $KCFLAGS h2u_kfuncs.c
for f in h2u_kern h2u_vfs h2u_buf h2u_fs; do
	cc -c -o $f.o $KCFLAGS $H/$f.c
done
# newfs_hammer2: the volume creation, shared as source; three names it has in common with the kernel
mkdir -p newfs
for f in $S/sbin/newfs_hammer2/mkfs_hammer2.c $S/sbin/hammer2/ondisk.c $S/sbin/hammer2/subs.c $S/sys/libkern/icrc32.c; do
	cc -c $SANF -g -O0 -o newfs/$(basename $f .c).o -I$S/sys -I$S/sbin/hammer2 \
	    -Dhammer2_get_volume=h2mkfs_get_volume -Dhammer2_init_volumes=h2mkfs_init_volumes \
	    -Dhammer2_breftype_to_str=h2mkfs_breftype_to_str $f
done
OBJS="$(ls hammer2_*.o | grep -v userland) vnode_if.o h2u_kern.o h2u_kfuncs.o h2u_vfs.o h2u_buf.o h2u_fs.o newfs/mkfs_hammer2.o newfs/ondisk.o newfs/subs.o newfs/icrc32.o"
cc -c -o h2u_prova.o $KCFLAGS $B/h2u_prova.c
cc -c -o h2u_prova3.o $KCFLAGS $B/h2u_prova3.c
cc -c $SANF -g -O0 -o h2u_prova3_mkfs.o -I$S/sys -I$S/sbin/hammer2 -I$S/sbin/newfs_hammer2 $B/h2u_prova3_mkfs.c
PROVE="h2u_prova.o h2u_prova3.o h2u_prova3_mkfs.o"
nm -u $OBJS $PROVE | awk 'NF==2{print $2} NF==1 && $1 !~ /:$/ {print $1}' | sort -u > und.txt
nm $OBJS $PROVE | awk '$2 ~ /^[TDBRCS]$/ {print $3}' | sort -u > def.txt
sh $H/h2u_genstubs.sh und.txt def.txt /lib/libc.so.7 /lib/libz.so.6 /lib/libmd.so.7 > h2u_stubs.c
grep -o 'h2u_unimplemented("[^"]*")' h2u_stubs.c | sed 's/.*("//; s/")//' > stub.txt
cc -c $SANF -g -O0 -o h2u_stubs.o h2u_stubs.c
printf '!<arch>\n' > libh2u.a
ar rc libh2u.a $OBJS h2u_stubs.o
# for makefs: one object, whose symbols are all local but the interface, so
# that the kernel's names (getblk, panic, ...) meet none of makefs' own
ld -r -o h2u_all.o $OBJS h2u_stubs.o
/usr/bin/objcopy --wildcard --keep-global-symbol='h2fs_*' --keep-global-symbol='hammer2_mkfs*' h2u_all.o
cc $SANF -g -o h2u_prova h2u_prova.o libh2u.a -lz -lmd
cc $SANF -g -o h2u_prova3 h2u_prova3.o h2u_prova3_mkfs.o libh2u.a -lz -lmd
echo "collegato: $(ls -l h2u_prova3 | awk '{print $5}') byte, stub: $(wc -l < stub.txt)"
