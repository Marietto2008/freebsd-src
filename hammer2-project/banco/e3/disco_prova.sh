#!/bin/sh
# disco_prova.sh -- prove del 06/12 pomeriggio (BE da BIOS, passphrase GELI dei dischi estranei): un disco IBRIDO
# come l'Hitachi (p1 ESP con loader.efi, p2 freebsd-boot con pmbr + gpthammer2boot, p3 HAMMER2) fatto con makefs e
# mkimg dalla radice di disco_makefs.sh, con TUTTI i binari nuovi: loader BIOS, gpthammer2boot, loader.efi,
# hammer2be. In piu' una ESP da sola (solo loader.efi, nessuna radice) e due dischi vuoti per GELI (dati e radice),
# da preparare dentro la VM. La cartella di partenza NON cambia (clone con hard link, file nuovi rinominati sopra).
# Uscita: prove-makefs/prova-<ora>/{ibrido,esp-sola,geli-dati,geli-radice}.img.   [claude 06/12/2026]
set -eu
H=/mnt/linuxulator2/vm/hammer2
O=$H/obj/mnt/linuxulator2/vm/hammer2/src/amd64.amd64
MAKEFS=$O/usr.sbin/makefs/makefs
MKIMG=$O/usr.bin/mkimg/mkimg
DA=${DA:-$H/prove-makefs/disco-20261201-162911}
LOADER=$O/stand/i386/loader_lua/loader_lua
BOOT=$O/stand/i386/gpthammer2boot/gpthammer2boot
PMBR=$O/stand/i386/pmbr/pmbr
EFI=$O/stand/efi/loader_lua/loader_lua.efi
BE=$O/sbin/hammer2be/hammer2be
ELI=$O/sys/modules/geom/geom_eli/geom_eli.ko
for f in "$MAKEFS" "$MKIMG" "$LOADER" "$BOOT" "$PMBR" "$EFI" "$BE" "$ELI" "$DA/radice/METALOG"; do
	[ -f "$f" ] || { echo "manca $f"; exit 1; }
done
W=$H/prove-makefs/prova-$(date +%Y%m%d-%H%M%S)
R=$W/registro.txt
mkdir -p "$W/esp/EFI/BOOT"
echo "== clone con hard link di $DA/radice" | tee -a "$R"
cp -Rl "$DA/radice" "$W/radice"
# la console giusta per i due loader: i nomi che un loader non conosce vengono saltati
printf 'console="comconsole,vidconsole,efi"\nboot_multicons="YES"\ncomconsole_speed="115200"\nautoboot_delay="3"\n' > "$W/loader.conf"
# GELI_LOAD=no: senza geom_eli_load (il loader deve caricarlo da solo quando apre una radice cifrata)
[ "${GELI_LOAD:-si}" = no ] || echo 'geom_eli_load="YES"' >> "$W/loader.conf"
printf '# HAMMER2 root: no "/" line, the loader passes vfs.root.mountfrom (hammer2(4)).\n' > "$W/fstab"
python3 "$H/banco/e3/sostituisci.py" "$W/radice" "$LOADER" "$BOOT" "$W/loader.conf" "$W/fstab" | tee -a "$R"
# loader.efi e hammer2be: scritti accanto e rinominati sopra il collegamento, size= aggiornato nel METALOG
python3 - "$W/radice" "$EFI" "$BE" "$ELI" <<'FINE_EXTRA' | tee -a "$R"
import os, re, shutil, sys
radice, efi, be, eli = sys.argv[1:5]
nuovi = {"boot/loader.efi": (efi, 0o555), "boot/loader_lua.efi": (efi, 0o555), "sbin/hammer2be": (be, 0o555),
    "boot/kernel/geom_eli.ko": (eli, 0o555)}
for rel, (src, modo) in nuovi.items():
    dest = os.path.join(radice, rel)
    shutil.copyfile(src, dest + ".nuovo"); os.chmod(dest + ".nuovo", modo); os.replace(dest + ".nuovo", dest)
    print("sostituito %s (%d byte)" % (rel, os.path.getsize(dest)))
ml = os.path.join(radice, "METALOG")
righe = []
for l in open(ml):
    for rel, (src, modo) in nuovi.items():
        if l.startswith("./" + rel + " "):
            l = re.sub(r"size=\d+", "size=%d" % os.path.getsize(src), l)
    righe.append(l)
with open(ml + ".nuovo", "w") as f:
    f.writelines(righe)
os.replace(ml + ".nuovo", ml)
FINE_EXTRA
echo "== makefs -t hammer2" | tee -a "$R"
( cd "$W/radice" && "$MAKEFS" -t hammer2 -D -N "$W/radice/etc" -o label=ROOT "$W/radice.img" METALOG ) >> "$R" 2>&1
echo "== ESP" | tee -a "$R"
cp "$EFI" "$W/esp/EFI/BOOT/BOOTX64.EFI"
"$MAKEFS" -t msdos -o fat_type=32 -o sectors_per_cluster=1 -o volume_label=EFISYS -s 260m "$W/esp.img" "$W/esp" >> "$R" 2>&1
echo "== mkimg: ibrido ed ESP da sola" | tee -a "$R"
"$MKIMG" -s gpt -b "$PMBR" -p efi/efiboot0:="$W/esp.img" -p freebsd-boot/gptboot0:="$BOOT" \
    -p dragonfly-hammer2/hammer2root0:="$W/radice.img" -o "$W/ibrido.img" >> "$R" 2>&1
"$MKIMG" -s gpt -p efi/efisola0:="$W/esp.img" -o "$W/esp-sola.img" >> "$R" 2>&1
truncate -s 512m "$W/geli-dati.img"
truncate -s 8g "$W/geli-radice.img"
ls -ls "$W"/*.img | tee -a "$R"
echo "$W"
