#!/bin/sh
# cifra_disco.sh -- rende UN disco, scelto per nome E per seriale, un disco avviabile con la radice HAMMER2 dentro
# GELI, come l'Hitachi delle prove del 06/12: p1 ESP (loader.efi), p2 freebsd-boot da 512K (pmbr + gpthammer2boot),
# p3 GELI senza il flag -g (la passphrase la chiedono i loader del ramo su questo disco, i loader di serie degli
# altri sistemi non la vedono) e dentro HAMMER2 con il PFS ROOT; avvio UEFI e BIOS.
# Nessun altro disco viene toccato. Va eseguito da root in un sistema con HAMMER2 (il ramo hammer2-root: per
# esempio la VM di appoggio con il disco passato come secondo disco).
#
#   sh cifra_disco.sh DISCO SERIALE [ORIGINE]
#
# DISCO: nome del disco senza /dev (ada2, vtbd1). SERIALE: il suo «Disk ident» (diskinfo -v): se non coincide lo
# script si ferma. ORIGINE: cartella del sistema da copiare (default /, il sistema in esecuzione).
# Il disco viene CANCELLATO: lo script mostra cosa c'e' e chiede di scrivere la conferma.
# Variabili: DIM (dimensione della partizione GELI, es. 30g; default il resto del disco), PASSFILE (file con la
# passphrase, per le prove; senza, geli la chiede due volte da tastiera), SI=1 (nessuna domanda, solo per le prove).
# [claude 06/12/2026]
set -eu
DISCO=${1:?uso: sh cifra_disco.sh DISCO SERIALE [ORIGINE]}
SERIALE=${2:?manca il seriale del disco (diskinfo -v /dev/DISCO)}
ORIGINE=${3:-/}
DISCO=${DISCO#/dev/}
[ "$(id -u)" = 0 ] || { echo "serve root"; exit 1; }
[ -c "/dev/$DISCO" ] || { echo "/dev/$DISCO non esiste"; exit 1; }
for p in newfs_hammer2 hammer2 geli gpart newfs_msdos; do
	command -v "$p" >/dev/null || { echo "manca $p: serve un sistema con HAMMER2"; exit 1; }
done
for f in boot/loader.efi boot/pmbr boot/gpthammer2boot boot/kernel/kernel boot/kernel/geom_eli.ko; do
	[ -f "$ORIGINE/$f" ] || { echo "manca $ORIGINE/$f"; exit 1; }
done

# 1. e' proprio quel disco?
s=$(diskinfo -v "/dev/$DISCO" | awk '/Disk ident/ {print $1}')
[ "$s" = "$SERIALE" ] || { echo "/dev/$DISCO ha il seriale '$s', non '$SERIALE': mi fermo"; exit 1; }

# 2. nessuno lo usa: radice, filesystem montati, swap, GELI, gmirror aprono il disco (Mode diverso da r0w0e0)
modo=$(geom disk list "$DISCO" | awk '/Mode:/ {print $2; exit}')
[ "$modo" = r0w0e0 ] || { echo "/dev/$DISCO e' in uso (Mode $modo): smonta, stacca GELI/swap e riprova"; exit 1; }

# 3. conferma
echo "Disco /dev/$DISCO, seriale $s, $(diskinfo "/dev/$DISCO" | awk '{printf "%.1f GB", $3/1e9}'):"
gpart show -l "$DISCO" 2>/dev/null || echo "(nessuna tabella delle partizioni)"
if [ "${SI:-}" != 1 ]; then
	printf 'Tutto il contenuto di /dev/%s verra'"'"' CANCELLATO. Scrivi «CANCELLA %s» per continuare: ' "$DISCO" "$DISCO"
	read -r risposta
	[ "$risposta" = "CANCELLA $DISCO" ] || { echo "non confermato: niente e' stato toccato"; exit 1; }
fi

# etichette uniche: le ultime 6 cifre del seriale
SUF=$(printf '%s' "$s" | tr -cd 'A-Za-z0-9' | tail -c 6)
ESP=h2esp-$SUF; BOOT=h2boot-$SUF; GELI=h2geli-$SUF

echo "== partizioni"
gpart destroy -F "$DISCO" >/dev/null 2>&1 || true
gpart create -s gpt "$DISCO"
gpart add -t efi -s 260m -l "$ESP" "$DISCO"
# 512K come bsdinstall: piu' grande del codice d'avvio, l'ultimo settore resta a hammer2be (boot environment da BIOS)
gpart add -t freebsd-boot -s 512k -l "$BOOT" "$DISCO"
gpart add -t dragonfly-hammer2 ${DIM:+-s $DIM} -l "$GELI" "$DISCO"
P3=$(gpart show -p "$DISCO" | awk '/dragonfly-hammer2/ {print $3}')
P1=$(gpart show -p "$DISCO" | awk '/ efi / {print $3}')

echo "== codice d'avvio BIOS e ESP"
gpart bootcode -b "$ORIGINE/boot/pmbr" -p "$ORIGINE/boot/gpthammer2boot" -i 2 "$DISCO"
newfs_msdos -F 32 -c 1 -L EFISYS "/dev/$P1" >/dev/null
T=$(mktemp -d /tmp/cifra_disco.XXXXXX)
mount -t msdosfs "/dev/$P1" "$T"
mkdir -p "$T/EFI/BOOT"
cp "$ORIGINE/boot/loader.efi" "$T/EFI/BOOT/BOOTX64.EFI"
umount "$T"

echo "== GELI (senza -g: la passphrase la chiede il loader di questo disco, gli altri sistemi la ignorano)"
if [ -n "${PASSFILE:-}" ]; then
	geli init -s 4096 -J "$PASSFILE" "$P3"
	geli attach -j "$PASSFILE" "$P3"
else
	geli init -s 4096 "$P3"
	geli attach "$P3"
fi

echo "== HAMMER2"
newfs_hammer2 -L ROOT "/dev/$P3.eli" >/dev/null
mount -t hammer2 "/dev/$P3.eli@ROOT" "$T"

echo "== copia di $ORIGINE"
# HAMMER2 restituisce lo spazio dei blocchi riscritti solo con bulkfree (due passate): una copia grande su un
# volume nuovo lo riempie prima (06/12: 1,8 GB di /usr avevano occupato 7,2 GB di 7,4). Durante la copia bulkfree
# gira di continuo, come nel soak (buildworld con bulkfree). Restano fuori i filesystem montati sotto ORIGINE e
# le cartelle di sistema volatili.
escl="--exclude ./dev --exclude ./tmp --exclude ./var/run --exclude ./proc"
for m in $(mount -p | awk '{print $2}'); do
	case "$m" in
	"$ORIGINE"|/) ;;
	"${ORIGINE%/}"/*) escl="$escl --exclude .${m#${ORIGINE%/}}" ;;
	esac
done
FINE=$(mktemp /tmp/cifra_disco_fine.XXXXXX)
( while [ ! -s "$FINE" ]; do hammer2 bulkfree "$T" >/dev/null 2>&1 || true; sleep 2; done ) &
LIBERA=$!
( cd "$ORIGINE" && tar -cf - $escl . 2>/dev/null ) | ( cd "$T" && tar -xpf - ) || ESITO=$?
echo finita >| "$FINE"
wait "$LIBERA"
hammer2 bulkfree "$T" >/dev/null; hammer2 bulkfree "$T" >/dev/null
[ "${ESITO:-0}" = 0 ] || { echo "la copia e' fallita (tar $ESITO): il disco e' incompleto"; exit 1; }
mkdir -p "$T/dev" "$T/tmp" "$T/proc" "$T/var/run" "$T/boot/efi"
chmod 1777 "$T/tmp"

echo "== configurazione"
grep -q '^geom_eli_load=' "$T/boot/loader.conf" 2>/dev/null || echo 'geom_eli_load="YES"' >> "$T/boot/loader.conf"
printf '# HAMMER2 root: no "/" line, the loader passes vfs.root.mountfrom (hammer2(4)).\n/dev/gpt/%s\t/boot/efi\tmsdosfs\trw,failok\t0\t0\n' "$ESP" > "$T/etc/fstab"
df -h "$T"
sync
umount "$T"
geli detach "$P3.eli"
gpart show -l "$DISCO"
geli dump "$P3" | grep -i flags
echo "FATTO: /dev/$DISCO avvia da UEFI (ESP $ESP) e da BIOS (pmbr + gpthammer2boot), radice HAMMER2 in $P3.eli"
