#!/bin/sh
# disco_makefs.sh -- P6 (b) tappa 5: un disco UEFI avviabile fatto SOLO con makefs e mkimg, come le immagini di
# release (release/tools/vmimage.subr): installworld/distribution/installkernel -DNO_ROOT in una cartella di appoggio
# nuova, i file di configurazione aggiunti al METALOG, makefs -t hammer2 dal METALOG, l'ESP con makefs -t msdos,
# mkimg -s gpt. Gli strumenti sono quelli appena costruiti in obj/ (makefs, mkimg).
# Uscita: prove-makefs/disco-<ora>/disco.img; registro accanto.   [claude 01/12/2026]
# DIM=96g: dimensione minima della radice (makefs -s), per il soak di §5.2 (buildworld sulla radice).   [claude 02/12]
set -eu
H=/mnt/linuxulator2/vm/hammer2
O=$H/obj/mnt/linuxulator2/vm/hammer2/src/amd64.amd64
MAKEFS=$O/usr.sbin/makefs/makefs
MKIMG=$O/usr.bin/mkimg/mkimg
# disco_makefs.sh CARTELLA: rifa solo makefs/ESP/mkimg su una cartella di appoggio gia' installata e configurata
if [ -n "${1:-}" ]; then
	W=$1; D=$W/radice; R=$W/registro.txt
	[ -f "$D/METALOG" ] || { echo "manca $D/METALOG"; exit 1; }
	echo "== di nuovo da makefs, $(date)" | tee -a "$R"
else
TS=$(date +%Y%m%d-%H%M%S)
W=$H/prove-makefs/disco-$TS
D=$W/radice
mkdir -p "$W" "$D" "$W/esp/EFI/BOOT"
R=$W/registro.txt
export MAKEOBJDIRPREFIX=$H/obj SRCCONF=$H/banco/src.conf __MAKE_CONF=/dev/null SRC_ENV_CONF=/dev/null
echo "== installworld/distribution/installkernel in $D" | tee -a "$R"
make -C $H/src -DNO_ROOT DESTDIR="$D" installworld distribution >> "$R" 2>&1
make -C $H/src -DNO_ROOT DESTDIR="$D" installkernel KERNCONF=HAMMER2 KERNCONFDIR=$H/banco/conf >> "$R" 2>&1

# configurazione: un file nuovo o riscritto va anche nel METALOG
aggiungi() {	# percorso-relativo modo
	echo "./$1 type=file uname=root gname=wheel mode=$2" >> "$D/METALOG"
}
printf '# HAMMER2 root: no "/" line, the loader passes vfs.root.mountfrom (hammer2(4)).\n/dev/gpt/efiboot0\t/boot/efi\tmsdosfs\trw\t2\t2\n' > "$D/etc/fstab"
aggiungi etc/fstab 0644
mkdir -p "$D/boot/efi"
echo "./boot/efi type=dir uname=root gname=wheel mode=0755" >> "$D/METALOG"
printf 'console="comconsole,efi"\nboot_multicons="YES"\n' > "$D/boot/loader.conf"
aggiungi boot/loader.conf 0644
printf 'hostname="h2makefs"\nifconfig_DEFAULT="DHCP"\nsshd_enable="YES"\n' > "$D/etc/rc.conf"
aggiungi etc/rc.conf 0644
mkdir -p "$D/root/.ssh"
echo "./root/.ssh type=dir uname=root gname=wheel mode=0700" >> "$D/METALOG"
cat $HOME/.ssh/id_ed25519.pub > "$D/root/.ssh/authorized_keys"
aggiungi root/.ssh/authorized_keys 0600
printf '\nPermitRootLogin prohibit-password\n' >> "$D/etc/ssh/sshd_config"
echo "voci nel METALOG: $(wc -l < "$D/METALOG")" | tee -a "$R"
fi

echo "== makefs -t hammer2" | tee -a "$R"
# come vmimage.subr: METALOG ordinato, percorsi relativi alla cartella di appoggio
sort -o "$D/METALOG" "$D/METALOG"
( cd "$D" && /usr/bin/time -l "$MAKEFS" -t hammer2 -D -N "$D/etc" ${DIM:+-s $DIM} -o label=ROOT "$W/radice.img" METALOG ) >> "$R" 2>&1
echo "== makefs -t msdos (ESP)" | tee -a "$R"
cp "$D/boot/loader.efi" "$W/esp/EFI/BOOT/BOOTX64.EFI"
"$MAKEFS" -t msdos -o fat_type=32 -o sectors_per_cluster=1 -o volume_label=EFISYS -s 260m "$W/esp.img" "$W/esp" >> "$R" 2>&1
echo "== mkimg -s gpt" | tee -a "$R"
"$MKIMG" -s gpt -p efi/efiboot0:="$W/esp.img" -p dragonfly-hammer2/hammer2root0:="$W/radice.img" -o "$W/disco.img" >> "$R" 2>&1
ls -ls "$W"/*.img | tee -a "$R"
echo "$W/disco.img"
