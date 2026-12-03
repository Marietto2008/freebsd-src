#!/bin/sh
# immagine-ufs.sh -- progetto HAMMER2 radice: immagine di prova con radice UFS, world e kernel dell'albero del
# progetto (KERNCONF, default HAMMER2), per G0: HAMMER2 si prova su un secondo disco, non e' ancora la radice.
# Senza root, come gli script di release: installworld/installkernel/distribution -DNO_ROOT (METALOG), poi
# makefs -t ffs e mkimg (GPT, una partizione freebsd-ufs). Ogni costruzione va in una cartella nuova.
#
#   sh immagine-ufs.sh [CONF]     -> stampa il percorso dell'immagine
#
# Variabili: H (radice del progetto), JOBS, DIMENSIONE (default 24g).
set -eu
H=${H:-/mnt/linuxulator2/vm/hammer2}
SRC=$H/src
# Guardia (21/11/2026: la prima build ha riempito il disco radice dell'host, perche' /mnt/linuxulator2 e' una
# cartella della radice UFS e solo le sue sottocartelle sono dataset ZFS): mai sul filesystem della radice, e
# almeno MIN_GB liberi.
MIN_GB=${MIN_GB:-100}
[ "$(df "$H" | awk 'NR==2 {print $6}')" != / ] || { echo "ERRORE: $H sta sul filesystem della radice"; exit 1; }
[ "$(df -k "$H" | awk 'NR==2 {print int($4/1048576)}')" -ge "$MIN_GB" ] || { echo "ERRORE: meno di $MIN_GB GB liberi in $H"; exit 1; }
CONF=${1:-HAMMER2}
JOBS=${JOBS:-$(( $(sysctl -n hw.ncpu) - 2 ))}
DIMENSIONE=${DIMENSIONE:-24g}
TS=$(date +%Y%m%d-%H%M%S)
DEST=${DEST_ESISTENTE:-$H/dest/ufs-$CONF-$TS}	# DEST_ESISTENTE: riusa un'installazione gia' fatta (salta make)
IMG=$H/immagini/ufs-$CONF-$TS.img
REG=$H/registri
mkdir -p "$DEST" "$H/immagini" "$REG"

export MAKEOBJDIRPREFIX=$H/obj
export SRCCONF=$H/banco/src.conf
export __MAKE_CONF=/dev/null
export SRC_ENV_CONF=/dev/null
KCONFDIR=$H/banco/conf; [ -f "$KCONFDIR/$CONF" ] || KCONFDIR=$SRC/sys/amd64/conf

LOG=$REG/immagine-ufs-$TS.log
if [ -n "${DEST_ESISTENTE:-}" ]; then
	[ -f "$DEST/METALOG" ] || { echo "manca $DEST/METALOG"; exit 1; }
	echo "riuso l'installazione in $DEST"
else
echo "installazione in $DEST (registro $LOG)"
make -C "$SRC" -j"$JOBS" -DNO_ROOT DESTDIR="$DEST" installworld distribution \
	> "$LOG" 2>&1 || { tail -30 "$LOG"; echo "installworld FALLITO"; exit 1; }
make -C "$SRC" -j"$JOBS" -DNO_ROOT DESTDIR="$DEST" installkernel KERNCONF="$CONF" KERNCONFDIR="$KCONFDIR" \
	>> "$LOG" 2>&1 || { tail -30 "$LOG"; echo "installkernel FALLITO"; exit 1; }
# anche GENERIC dello stesso albero, se costruito, come /boot/kernel.generic (prova di kldload hammer2)
if [ "$CONF" != GENERIC ] && [ -f "$MAKEOBJDIRPREFIX$SRC/amd64.amd64/sys/GENERIC/kernel" ]; then
	make -C "$SRC" -j"$JOBS" -DNO_ROOT DESTDIR="$DEST" installkernel KERNCONF=GENERIC INSTKERNNAME=kernel.generic \
		>> "$LOG" 2>&1 || { tail -30 "$LOG"; echo "installkernel GENERIC FALLITO"; exit 1; }
	echo "anche /boot/kernel.generic"
fi
fi

# file della VM di prova, registrati anche nel METALOG
aggiungi() {	# aggiungi <percorso relativo> <modo> ; contenuto da stdin
	mkdir -p "$DEST/$(dirname "$1")"
	cat > "$DEST/$1"
	echo "./$1 type=file uname=root gname=wheel mode=$2" >> "$DEST/METALOG"
}
printf '/dev/vtbd0p1\t/\tufs\trw\t1\t1\n' | aggiungi etc/fstab 0644
aggiungi etc/rc.conf 0644 <<'FINE_RC'
hostname="h2prova"
sendmail_enable="NONE"
dumpdev="AUTO"
ifconfig_DEFAULT="DHCP"
sshd_enable="YES"
# FreeBSD: PermitRootLogin no di default; nella VM di prova root entra solo con la chiave
sshd_flags="-o PermitRootLogin=prohibit-password"
# la radice subisce centinaia di bhyvectl --destroy (ciclo dei crash di G0): senza soft updates il 24/11, giro 293,
# il preen si e' fermato su PARTIALLY TRUNCATED INODE e la VM e' rimasta in utente singolo. Con fsck -y al boot
# la riparazione e' automatica. (Il journal SU+J va acceso dopo, nella VM: tunefs -j enable in utente singolo.)
fsck_y_enable="YES"
FINE_RC
aggiungi boot/loader.conf 0644 <<'FINE_LOADER'
autoboot_delay="1"
console="comconsole"
FINE_LOADER
# accesso SSH di root con la chiave di chi costruisce l'immagine (VM di prova)
CHIAVE=${CHIAVE:-$HOME/.ssh/id_ed25519.pub}
if [ -f "$CHIAVE" ]; then
	mkdir -p "$DEST/root/.ssh"
	echo "./root/.ssh type=dir uname=root gname=wheel mode=0700" >> "$DEST/METALOG"
	aggiungi root/.ssh/authorized_keys 0600 < "$CHIAVE"
fi
# il driver dei test: se il secondo disco porta /prova/avvia.sh lo esegue all'avvio (G0)
aggiungi etc/rc.local 0755 <<'FINE_RCLOCAL'
#!/bin/sh
[ -x /root/prova/avvia.sh ] && /root/prova/avvia.sh
FINE_RCLOCAL

# cartelle presenti ma non nel METALOG (installkernel con INSTKERNNAME non registra la sua): aggiunte come
# fa release/tools/vmimage.subr
(cd "$DEST" && find . -type d | sort) > "$DEST/METALOG.cartelle-tutte"
grep ' type=dir' "$DEST/METALOG" | awk '{print $1}' | sort -u > "$DEST/METALOG.cartelle-note"
comm -23 "$DEST/METALOG.cartelle-tutte" "$DEST/METALOG.cartelle-note" | while read -r d; do
	echo "$d type=dir uname=root gname=wheel mode=0755" >> "$DEST/METALOG"
	echo "aggiunta al METALOG: $d"
done

# makefs vuole ogni cartella prima del suo contenuto: METALOG ordinato (intestazione #mtree in cima)
{ grep '^#' "$DEST/METALOG"; grep -v '^#' "$DEST/METALOG" | env -i LC_COLLATE=C sort; } > "$DEST/METALOG.ordinato"

UFS=$H/immagini/ufs-$CONF-$TS.ufs
makefs -D -t ffs -B little -o version=2,label=h2prova,softupdates=1 -s "$DIMENSIONE" -F "$DEST/METALOG.ordinato" -N "$DEST/etc" "$UFS" "$DEST" >> "$LOG" 2>&1 \
	|| { tail -20 "$LOG"; echo "makefs FALLITO"; exit 1; }
mkimg -s gpt -p freebsd-ufs:="$UFS" -o "$IMG" >> "$LOG" 2>&1 || { tail -20 "$LOG"; echo "mkimg FALLITO"; exit 1; }
echo "$IMG"
