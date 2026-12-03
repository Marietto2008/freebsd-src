#!/bin/sh
# radice-h2-tar.sh -- G1: world e kernel dell'albero del progetto installati senza root in una cartella, poi un tar
# costruito dal METALOG (proprietari e permessi giusti, come le immagini di release) da scompattare nella VM su un
# volume HAMMER2 (PFS ROOT), e la cartella di boot per bhyveload -h (kernel + loader.conf con la radice HAMMER2).
#
#   sh radice-h2-tar.sh [CONF]     -> stampa il percorso del tar e della cartella di boot
# Variabili: H, JOBS, ROOTSPEC (default /dev/vtbd0p1@ROOT).
set -eu
H=${H:-/mnt/linuxulator2/vm/hammer2}
SRC=$H/src
[ "$(df "$H" | awk 'NR==2 {print $6}')" != / ] || { echo "ERRORE: $H sta sulla radice"; exit 1; }
CONF=${1:-HAMMER2}
JOBS=${JOBS:-$(( $(sysctl -n hw.ncpu) - 2 ))}
ROOTSPEC=${ROOTSPEC:-/dev/vtbd0p1@ROOT}
TS=$(date +%Y%m%d-%H%M%S)
DEST=$H/dest/h2radice-$TS
OUT=$H/immagini/h2radice-$TS
mkdir -p "$DEST" "$OUT" "$H/registri"
export MAKEOBJDIRPREFIX=$H/obj SRCCONF=$H/banco/src.conf __MAKE_CONF=/dev/null SRC_ENV_CONF=/dev/null
KCONFDIR=$H/banco/conf; [ -f "$KCONFDIR/$CONF" ] || KCONFDIR=$SRC/sys/amd64/conf
LOG=$H/registri/radice-h2-tar-$TS.log
echo "installazione in $DEST (registro $LOG)"
make -C "$SRC" -j"$JOBS" -DNO_ROOT DESTDIR="$DEST" installworld distribution > "$LOG" 2>&1 \
	|| { tail -30 "$LOG"; echo "installworld FALLITO"; exit 1; }
make -C "$SRC" -j"$JOBS" -DNO_ROOT DESTDIR="$DEST" installkernel KERNCONF="$CONF" KERNCONFDIR="$KCONFDIR" >> "$LOG" 2>&1 \
	|| { tail -30 "$LOG"; echo "installkernel FALLITO"; exit 1; }

aggiungi() {	# aggiungi <percorso relativo> <modo> ; contenuto da stdin
	mkdir -p "$DEST/$(dirname "$1")"
	cat > "$DEST/$1"
	echo "./$1 type=file uname=root gname=wheel mode=$2" >> "$DEST/METALOG"
}
# la radice e' il PFS ROOT; passno 1: fsck(8) la controlla a ogni avvio (fsck_hammer2 accetta vol@pfs, 6be46d4d5)
printf '%s\t/\thammer2\trw\t1\t1\n' "$ROOTSPEC" | aggiungi etc/fstab 0644
aggiungi etc/rc.conf 0644 <<'FINE_RC_H2R'
hostname="h2radice"
sendmail_enable="NONE"
dumpdev="AUTO"
ifconfig_DEFAULT="DHCP"
sshd_enable="YES"
sshd_flags="-o PermitRootLogin=prohibit-password"
FINE_RC_H2R
aggiungi boot/loader.conf 0644 <<FINE_LOADER_H2R
autoboot_delay="1"
console="comconsole"
vfs.root.mountfrom="hammer2:$ROOTSPEC"
FINE_LOADER_H2R
CHIAVE=${CHIAVE:-$HOME/.ssh/id_ed25519.pub}
mkdir -p "$DEST/root/.ssh"
echo "./root/.ssh type=dir uname=root gname=wheel mode=0700" >> "$DEST/METALOG"
aggiungi root/.ssh/authorized_keys 0600 < "$CHIAVE"

# cartelle presenti ma non nel METALOG, come immagine-ufs.sh
(cd "$DEST" && find . -type d | sort) > "$DEST/METALOG.cartelle-tutte"
grep ' type=dir' "$DEST/METALOG" | awk '{print $1}' | sort -u > "$DEST/METALOG.cartelle-note"
comm -23 "$DEST/METALOG.cartelle-tutte" "$DEST/METALOG.cartelle-note" | while read -r d; do
	echo "$d type=dir uname=root gname=wheel mode=0755" >> "$DEST/METALOG"
done
{ grep '^#' "$DEST/METALOG"; grep -v '^#' "$DEST/METALOG" | env -i LC_COLLATE=C sort; } > "$DEST/METALOG.ordinato"
# tar dal METALOG: bsdtar applica uname/gname/mode/flags del manifesto, non quelli dei file su disco
(cd "$DEST" && tar -cf "$OUT/radice.tar" @METALOG.ordinato) >> "$LOG" 2>&1 || { tail -20 "$LOG"; echo "tar FALLITO"; exit 1; }
# cartella di boot per bhyveload -h: kernel e moduli, loader.conf con la radice HAMMER2 e nessuna opzione
mkdir -p "$OUT/boot-h/boot"
cp -Rp "$DEST/boot/kernel" "$DEST/boot/defaults" "$DEST/boot/device.hints" "$DEST/boot/loader.conf" "$OUT/boot-h/boot/"
for d in lua; do [ -d "$DEST/boot/$d" ] && cp -Rp "$DEST/boot/$d" "$OUT/boot-h/boot/"; done
echo "$OUT/radice.tar"
echo "$OUT/boot-h"
