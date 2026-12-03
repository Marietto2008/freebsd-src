#!/bin/sh
# prova_c3f_isola.sh -- isolare l'anomalia di G3 C3f (30/11): dopo «cp v.buono v.img» il volume letto via md(4) non ha
# piu' le intestazioni. Stessi passi di prova_g3_fsck.sh, con il magic della zona 0 letto dopo ogni passo. File in /var/g4.
set -u
D=/var/g4; mkdir -p $D; cd $D || exit 1
z() { dd if="$1" bs=64k count=1 2>/dev/null | dd bs=8 count=1 2>/dev/null | od -An -tx8 | tr -d ' '; }
bl() { stat -f %b "$1"; }
say() { echo "C3F: $*"; }
truncate -s 3g v.img; u=$(mdconfig -a -t vnode -f v.img)
newfs_hammer2 -L DATA /dev/$u > newfs.txt 2>&1
say "1 dopo newfs via md: md=$(z /dev/$u) file=$(z v.img) blocchi=$(bl v.img)"
cp v.img v.buono
say "2 dopo cp v.img v.buono (md attaccato): v.buono=$(z v.buono) blocchi=$(bl v.buono)"
mdconfig -d -u ${u#md}
say "3 dopo mdconfig -d: v.img=$(z v.img) v.buono=$(z v.buono)"
printf 'X' | dd of=v.img bs=1 seek=300 conv=notrunc 2>/dev/null
say "4 dopo dd notrunc: v.img=$(z v.img)"
cp v.buono v.img
say "5 dopo cp v.buono v.img: v.img=$(z v.img) blocchi=$(bl v.img) sha v.img=$(sha256 -q v.img | cut -c1-12) v.buono=$(sha256 -q v.buono | cut -c1-12)"
u=$(mdconfig -a -t vnode -f v.img)
say "6 riattaccato: md=$(z /dev/$u) file=$(z v.img)"
mdconfig -d -u ${u#md}
sync; sleep 6
say "7 dopo sync: v.img=$(z v.img) v.buono=$(z v.buono) sha v.img=$(sha256 -q v.img | cut -c1-12) v.buono=$(sha256 -q v.buono | cut -c1-12)"
