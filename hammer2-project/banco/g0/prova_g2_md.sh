#!/bin/sh
# prova_g2_md.sh -- G2, dentro la VM h2radice: l'etichetta /dev/hammer2id/<fsid> con volumi di prova su md(4) (file
# in /var/g2, mai dischi veri). B2 compare dopo newfs_hammer2; B3 sparisce con mdconfig -d; B4 intestazioni guastate;
# B5 un volume su due dispositivi. Uscita: righe «G2: ...».
set -u
say() { echo "G2: $*"; }
D=/var/g2; mkdir -p $D
fsid_di() { newfs_out=$1; sed -n 's/^vol-fsid: *//p' "$newfs_out" | head -1; }
etichetta() { [ -e "/dev/hammer2id/$1" ] && echo presente || echo assente; }
attendi() { i=0; while [ $i -lt 20 ]; do [ "$(etichetta $1)" = "$2" ] && return 0; sleep 0.25; i=$((i + 1)); done; return 1; }

# B2/B3: un volume, poi via il dispositivo
truncate -s 3g $D/a.img; u=$(mdconfig -a -t vnode -f $D/a.img)
newfs_hammer2 -L DATA /dev/$u > $D/newfs-a.txt 2>&1; f=$(fsid_di $D/newfs-a.txt)
# newfs scrive l'intestazione mentre tiene il dispositivo aperto: il taste avviene alla chiusura
attendi "$f" presente; say "B2 volume su $u, fsid $f: etichetta $(etichetta $f)"
glabel status | grep -i hammer2id | sed 's/^/G2:    /'
mdconfig -d -u ${u#md}; attendi "$f" assente; say "B3 dopo mdconfig -d: etichetta $(etichetta $f)"

# B4a: un byte cambiato in TUTTE le copie dell'intestazione (zone 0 e 1 di un volume da 3 GiB) -> nessuna etichetta
u=$(mdconfig -a -t vnode -f $D/a.img); attendi "$f" presente; say "B4 di nuovo attaccato: $(etichetta $f)"; mdconfig -d -u ${u#md}
cp $D/a.img $D/b.img
for z in 0 1; do printf 'X' | dd of=$D/b.img bs=1 seek=$((z * 2147483648 + 300)) conv=notrunc 2>/dev/null; done
u=$(mdconfig -a -t vnode -f $D/b.img); sleep 2; say "B4a tutte le copie guastate: etichetta $(etichetta $f)"; mdconfig -d -u ${u#md}
# B4b: guastata solo la copia della zona 0 -> resta quella della zona 1
cp $D/a.img $D/c.img
printf 'X' | dd of=$D/c.img bs=1 seek=300 conv=notrunc 2>/dev/null
u=$(mdconfig -a -t vnode -f $D/c.img); attendi "$f" presente; say "B4b guastata solo la zona 0: etichetta $(etichetta $f)"; mdconfig -d -u ${u#md}

# B5: un file system su due volumi -> nessuna etichetta
truncate -s 3g $D/m1.img $D/m2.img; u1=$(mdconfig -a -t vnode -f $D/m1.img); u2=$(mdconfig -a -t vnode -f $D/m2.img)
newfs_hammer2 -L DATA /dev/$u1 /dev/$u2 > $D/newfs-m.txt 2>&1; f2=$(fsid_di $D/newfs-m.txt); sleep 2
say "B5 volume su $u1+$u2, fsid ${f2:-?}: etichetta $(etichetta ${f2:-nessuno})"
mdconfig -d -u ${u1#md}; mdconfig -d -u ${u2#md}
ls /dev/hammer2id/ | sed 's/^/G2: in \/dev\/hammer2id: /'
