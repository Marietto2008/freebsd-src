#!/bin/sh
# albero_prova.sh DIR -- P6 (b) tappa 4: l'albero di collaudo di makefs -t hammer2 (come utente: niente chown ne'
# device, quelli vengono con la specifica mtree). DIR non deve esistere.   [claude 01/12/2026]
set -eu
D=${1:?cartella}
[ ! -e "$D" ] || { echo "$D esiste gia'"; exit 1; }
mkdir -p "$D"
cd "$D"
# dimensioni ai confini dei blocchi (64 KiB logici, 1 KiB di dati nell'inode)
: > dim-0
for n in 1 511 512 1023 1024 1025 4095 4096 65535 65536 65537 131072 1048577; do
	head -c "$n" /dev/urandom > "dim-$n"
done
head -c 5000000 /dev/urandom > casuale-5M
yes 'riga di testo che si comprime bene con lz4 e zlib' | head -c 20000000 > testo-20M
head -c 200000 /dev/zero > zeri-200K
# sparsi: dati, buco, dati, buco finale
truncate -s 100M sparso
printf 'inizio' | dd of=sparso conv=notrunc status=none
printf 'meta' | dd of=sparso bs=1M seek=50 conv=notrunc status=none
truncate -s 10G sparso-grande
printf 'fine' | dd of=sparso-grande bs=1M seek=10239 conv=notrunc status=none
# nomi
mkdir nomi
touch "nomi/con spazi" "nomi/àccénti-ünicode-日本語" "nomi/$(printf 'x%.0s' $(seq 1 255))"
# profondita' 40
p=profondo; for i in $(seq 1 40); do p="$p/l$i"; done; mkdir -p "$p"; echo fondo > "$p/fondo.txt"
# 12000 file in una cartella
mkdir tanti
i=0; while [ "$i" -lt 12000 ]; do echo "$i" > "tanti/f$i"; i=$((i + 1)); done
# link
ln -s dim-1 corto
ln -s "$(printf 'y%.0s' $(seq 1 200))" lungo-pendente
ln -s nomi link-a-cartella
ln dim-4096 fisico-1; mkdir altra; ln dim-4096 altra/fisico-2
mkfifo tubo
# permessi e tempi
touch -t 200001020304.05 vecchio; chmod 0600 vecchio
cp dim-1 suid; chmod 4755 suid
cp dim-1 sgid; chmod 2711 sgid
mkdir appiccicosa; chmod 1777 appiccicosa
mkdir sola-lettura; chmod 0555 sola-lettura
touch -t 199912312359.59 -a vecchio
chflags nodump dim-512
echo "albero pronto: $(find . | wc -l) voci"
