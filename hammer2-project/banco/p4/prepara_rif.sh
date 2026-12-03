#!/bin/sh
# prepara_rif.sh DISCO -- P4 S2, DENTRO la VM h2prova: volume HAMMER2 di riferimento per il lettore del loader su DISCO
# (un'immagine di prova aggiunta alla VM, mai un disco vero; rifiuta un disco con una tabella delle partizioni o gia'
# formattato). 20 cartelle /c-<comp>-k-<check> con setcomp/setcheck, in ognuna lo stesso insieme di file (kernel,
# moduli, file casuali di misure ai bordi dei blocchi, testo comprimibile, zeri, file sparsi, nomi lunghi, una
# cartella con 3000 voci, collegamenti simbolici relativi/assoluti/a catena, cartelle profonde, collegamenti fisici).
# Poi l'elenco visto dal KERNEL nello stesso formato di «h2read walk»: /root/rif-kernel.txt.   [claude 30/11/2026]
set -eu
D=${1:?disco, es. vtbd1}
[ -c "/dev/$D" ] || { echo "manca /dev/$D"; exit 1; }
if [ "${GIA_MONTATO:-0}" = 1 ]; then
	# ripresa: il volume appena creato da questo script e' gia' montato e vuoto
	mount -p | grep -q "^/dev/$D@DATA[[:space:]]*/mnt/rif[[:space:]]" || { echo "/dev/$D@DATA non e' su /mnt/rif"; exit 1; }
	[ -z "$(ls -A /mnt/rif)" ] || { echo "/mnt/rif non e' vuoto"; exit 1; }
else
	if gpart show "$D" > /dev/null 2>&1; then echo "$D ha una tabella delle partizioni: non lo tocco"; exit 1; fi
	if fstyp "/dev/$D" > /dev/null 2>&1; then echo "$D contiene gia' un file system: non lo tocco"; exit 1; fi
	newfs_hammer2 -L DATA "/dev/$D"
	mkdir -p /mnt/rif
	mount -t hammer2 "/dev/$D@DATA" /mnt/rif
fi

# l'insieme di file, una volta sola, su /root (UFS): se c'e' gia' si riusa (stesso contenuto fra un volume e l'altro)
S=/root/insieme
if [ ! -L $S/link-rotto ]; then
mkdir -p $S
cp /boot/kernel/kernel $S/kernel
mkdir -p $S/moduli
for m in zfs.ko if_bridge.ko geom_label.ko nmdm.ko; do [ -f /boot/kernel/$m ] && cp /boot/kernel/$m $S/moduli/; done
for n in 0 1 511 512 513 1023 1024 1025 4095 4096 16383 16384 16385 65535 65536 65537 131079 1048579; do
	dd if=/dev/random of=$S/casuale-$n bs=$n count=1 2>/dev/null || : > $S/casuale-$n
done
: > $S/casuale-0
dd if=/dev/random of=$S/casuale-10m bs=1m count=10 2>/dev/null
cat /usr/share/dict/web2 /usr/share/dict/web2 > $S/testo 2>/dev/null || jot 300000 > $S/testo
dd if=/dev/zero of=$S/zeri-1m bs=1m count=1 2>/dev/null
truncate -s 100m $S/sparso
printf 'INIZIO' | dd of=$S/sparso bs=1 seek=0 conv=notrunc 2>/dev/null
printf 'MEZZO' | dd of=$S/sparso bs=1 seek=52428800 conv=notrunc 2>/dev/null
printf 'FINE' | dd of=$S/sparso bs=1 seek=104857596 conv=notrunc 2>/dev/null
truncate -s 70000 $S/sparso-solo-buco
mkdir -p $S/tante
i=0; while [ $i -lt 3000 ]; do echo $i > $S/tante/voce-$i; i=$((i + 1)); done
N100=$(jot -b a 100 | tr -d '\n'); N255=$(jot -b b 255 | tr -d '\n')
echo cento > "$S/$N100"; echo massimo > "$S/$N255"
mkdir -p $S/prof; p=$S/prof; i=0; while [ $i -lt 30 ]; do p=$p/livello$i; i=$((i + 1)); done; mkdir -p $p; echo fondo > $p/file
ln -s kernel $S/link-relativo
ln -s ../kernel $S/moduli/link-su
ln -s link-relativo $S/link-catena
ln -s /c-lz4-k-xxhash64/testo $S/link-assoluto
ln -s non-esiste $S/link-rotto
ln $S/testo $S/testo-fisico
fi

for c in none autozero lz4 zlib; do
	for k in none disabled crc32 xxhash64 sha192; do
		d=/mnt/rif/c-$c-k-$k
		mkdir $d
		hammer2 setcomp $c $d > /dev/null
		hammer2 setcheck $k $d > /dev/null
		tar -C $S -cf - . | tar -C $d -xpf -
	done
done
sync

# l'elenco visto dal kernel, formato di h2read walk (senza seguire i collegamenti)
cd /mnt/rif
find . -mindepth 1 | sed 's,^\.,,' | sort | while IFS= read -r f; do
	if [ -L ".$f" ]; then echo "L $(readlink ".$f") $f"
	elif [ -d ".$f" ]; then echo "D $f"
	elif [ -f ".$f" ]; then echo "F $(sha256 -q ".$f") $(stat -f %z ".$f") $f"
	else echo "O ? $f"; fi
done > /root/rif-kernel.txt
cd /
umount /mnt/rif
fsck_hammer2 "/dev/$D" > /root/rif-fsck.txt 2>&1 && echo "fsck_hammer2 rc=0" || echo "fsck_hammer2 rc=$?"
echo "voci: $(wc -l < /root/rif-kernel.txt)"
