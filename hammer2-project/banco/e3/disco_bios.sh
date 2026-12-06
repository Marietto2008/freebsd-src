#!/bin/sh
# disco_bios.sh -- E3: disco GPT avviabile da BIOS con la radice HAMMER2: pmbr + gpthammer2boot in freebsd-boot,
# la radice fatta con makefs da una cartella di disco_makefs.sh (default disco-20261201-162911), con il loader BIOS
# nuovo (HAMMER2) e un loader.conf per la console BIOS. La cartella di partenza NON cambia: la radice e' clonata
# con hard link e ogni file da cambiare viene scritto nuovo e rinominato sopra il collegamento (sostituisci.py).
# LOADERCONF_EXTRA: righe in piu' per loader.conf (per esempio geom_eli_load="YES").
# Uscita: prove-makefs/bios-<ora>/disco-bios.img e radice.img.   [claude 06/12/2026]
set -eu
H=/mnt/linuxulator2/vm/hammer2
O=$H/obj/mnt/linuxulator2/vm/hammer2/src/amd64.amd64
MAKEFS=$O/usr.sbin/makefs/makefs
MKIMG=$O/usr.bin/mkimg/mkimg
DA=${DA:-$H/prove-makefs/disco-20261201-162911}
LOADER=$O/stand/i386/loader_lua/loader_lua
BOOT=$O/stand/i386/gpthammer2boot/gpthammer2boot
PMBR=$O/stand/i386/pmbr/pmbr
for f in "$MAKEFS" "$MKIMG" "$LOADER" "$BOOT" "$PMBR" "$DA/radice/METALOG"; do [ -f "$f" ] || { echo "manca $f"; exit 1; }; done
W=$H/prove-makefs/bios-$(date +%Y%m%d-%H%M%S)
R=$W/registro.txt
mkdir -p "$W"
echo "== clone con hard link di $DA/radice" | tee -a "$R"
cp -Rl "$DA/radice" "$W/radice"
printf 'console="comconsole,vidconsole"\nboot_multicons="YES"\ncomconsole_speed="115200"\n%s' "${LOADERCONF_EXTRA:-}" > "$W/loader.conf"
# un disco BIOS non ha ESP: fstab senza la riga di /boot/efi (con quella rc finisce in utente singolo)
printf '# HAMMER2 root: no "/" line, the loader passes vfs.root.mountfrom (hammer2(4)).\n' > "$W/fstab"
python3 "$H/banco/e3/sostituisci.py" "$W/radice" "$LOADER" "$BOOT" "$W/loader.conf" "$W/fstab" | tee -a "$R"
echo "== makefs -t hammer2" | tee -a "$R"
( cd "$W/radice" && "$MAKEFS" -t hammer2 -D -N "$W/radice/etc" -o label=ROOT "$W/radice.img" METALOG ) >> "$R" 2>&1
echo "== mkimg -s gpt -b pmbr" | tee -a "$R"
"$MKIMG" -s gpt -b "$PMBR" -p freebsd-boot/gptboot0:="$BOOT" -p dragonfly-hammer2/hammer2root0:="$W/radice.img" \
    -o "$W/disco-bios.img" >> "$R" 2>&1
ls -ls "$W"/*.img | tee -a "$R"
echo "$W/disco-bios.img"
