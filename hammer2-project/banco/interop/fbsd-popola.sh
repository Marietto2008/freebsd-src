#!/bin/sh
# fbsd-popola.sh DEV -- interop (brief 5.2), DENTRO FreeBSD (kernel #36): newfs_hammer2 di FreeBSD su DEV con il PFS DATA, montato in /mnt,
# riempito con varieta' (binari e pagine man con permessi e date, tre cartelle con compressione zlib/lz4/none, un
# file casuale da 300 MB, un file sparso, collegamenti fisici e simbolici, 2000 file piccoli, una cartella
# profonda), uno snapshot del PFS, il manifesto portabile scritto DENTRO il volume (MANIFESTO.fbsd), smontaggio e
# fsck_hammer2.   [claude 03/12/2026]
set -eu
DEV=${1:?dispositivo}
M=/mnt
newfs_hammer2 -L DATA "$DEV"
mount -t hammer2 "$DEV@DATA" "$M"
mkdir -p $M/bin $M/man8 $M/compr/zlib $M/compr/lz4 $M/compr/none $M/link $M/sparso $M/piccoli
cp -Rp /bin/. $M/bin/
cp -Rp /usr/share/man/man8/. $M/man8/
hammer2 setcomp zlib:9 $M/compr/zlib
hammer2 setcomp lz4 $M/compr/lz4
hammer2 setcomp none $M/compr/none
for d in zlib lz4 none; do
	cp -p /usr/share/misc/termcap $M/compr/$d/ 2>/dev/null || cp -p /etc/services $M/compr/$d/
	dd if=/dev/zero of=$M/compr/$d/zeri bs=1m count=8 2>/dev/null
	dd if=/dev/random of=$M/compr/$d/casuale bs=1m count=8 2>/dev/null
done
dd if=/dev/random of=$M/grande.bin bs=1m count=300 2>/dev/null
dd if=/dev/random of=$M/sparso/s bs=1m count=1 seek=500 2>/dev/null
ln $M/bin/ls $M/link/ls-fisico
ln -s ../bin/sh $M/link/sh-simbolico
for i in $(jot 2000); do echo "piccolo $i" > $M/piccoli/f$i; done
p=$M/profondo; for i in $(jot 40); do p=$p/livello$i; done; mkdir -p "$p"; echo fondo > "$p/fondo"
sync
hammer2 snapshot $M DATA.snap1
sh /root/manifesto-x.sh $M > /tmp/MANIFESTO.fbsd
cp /tmp/MANIFESTO.fbsd $M/MANIFESTO.fbsd
hammer2 -s $M pfs-list
df -h $M
sync
umount $M
fsck_hammer2 "$DEV"
echo "voci nel manifesto: $(wc -l < /tmp/MANIFESTO.fbsd)"
