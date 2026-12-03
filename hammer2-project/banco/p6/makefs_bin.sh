#!/bin/sh
# makefs_bin.sh -- P6 (b) tappa 4: compila sull'host il makefs dell'albero (senza zfs) e, se c'e' hammer2.c, il
# backend hammer2 collegato a libh2u.a di makefs_collega.sh. Uscita: obj-host/makefs-bin${SAN:+-san}/makefs.
# Variabile SAN=1 come negli altri script.   [claude 01/12/2026]
set -e
S=/mnt/linuxulator2/vm/hammer2/src
O=/mnt/linuxulator2/vm/hammer2/obj-host/makefs-bin${SAN:+-san}
L=/mnt/linuxulator2/vm/hammer2/obj-host/makefs-h2${SAN:+-san}
SANF=${SAN:+-fsanitize=address,undefined -fno-omit-frame-pointer}
M=$S/usr.sbin/makefs
mkdir -p $O
cd $O
CF="$SANF -g -O0 -I$M -I$S/contrib/mtree -I$S/contrib/mknod -I$S/lib/libnetbsd -DHAVE_STRUCT_STAT_ST_FLAGS=1 \
 -I$S/sys/fs/cd9660 -DMAKEFS -D_WANT_MSDOSFS_INTERNALS -I$S/sys/fs/msdosfs -I$S/sbin/newfs_msdos"
SRCS="$M/makefs.c $M/walk.c $M/mtree.c $M/cd9660.c $M/ffs.c $M/msdos.c $M/cd9660/*.c $M/msdos/*.c
 $M/ffs/ffs_alloc.c $M/ffs/ffs_balloc.c $M/ffs/ffs_bswap.c $M/ffs/ffs_subr.c $M/ffs/ufs_bmap.c $M/ffs/buf.c $M/ffs/mkfs.c
 $S/sys/ufs/ffs/ffs_tables.c $S/contrib/mtree/getid.c $S/contrib/mtree/misc.c $S/contrib/mtree/spec.c
 $S/sbin/newfs_msdos/mkfs_msdos.c $S/contrib/mknod/pack_dev.c $S/lib/libnetbsd/efun.c $S/lib/libnetbsd/strsuftoll.c $S/lib/libnetbsd/util.c"
H2=""
if [ -f $M/hammer2.c ]; then
	CF="$CF -DHAVE_HAMMER2"
	# the front end: makefs' side, with the userland headers of hammer2 and newfs_hammer2
	SRCS="$SRCS $M/hammer2.c"
	H2=1
fi
for f in $SRCS; do
	cc -c $CF -I$S/sys -I$S/sbin/hammer2 -I$S/sbin/newfs_hammer2 -o $(basename $f .c).o $f
done
LIBS="-lutil -lsbuf"
[ -z "$H2" ] || LIBS="$L/h2u_all.o $LIBS -lz -lmd"
cc $SANF -g -o makefs *.o $LIBS
echo "makefs: $(ls -l makefs | awk '{print $5}') byte"
