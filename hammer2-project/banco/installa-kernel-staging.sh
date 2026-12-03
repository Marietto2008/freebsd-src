#!/bin/sh
# installa-kernel-staging.sh CONF NOME -- installkernel di CONF in una cartella di appoggio (senza root, -DNO_ROOT),
# come /boot/NOME con i moduli, poi un tar in registri/: da copiare nella VM e scompattare con installa-dir.sh.
set -eu
H=${H:-/mnt/linuxulator2/vm/hammer2}
CONF=$1; NOME=$2
DEST=$H/obj/staging-$NOME
export MAKEOBJDIRPREFIX=$H/obj SRCCONF=$H/banco/src.conf __MAKE_CONF=/dev/null SRC_ENV_CONF=/dev/null
KCD=$H/banco/conf; [ -f "$KCD/$CONF" ] || KCD=$H/src/sys/amd64/conf
mkdir -p "$DEST"
make -C "$H/src" -DNO_ROOT DESTDIR="$DEST" installkernel KERNCONF="$CONF" KERNCONFDIR="$KCD" INSTKERNNAME="$NOME" \
	> "$H/registri/installkernel-$NOME.log" 2>&1 || { tail -20 "$H/registri/installkernel-$NOME.log"; exit 1; }
tar -C "$DEST/boot" -cf "$H/registri/$NOME.tar" "$NOME"
ls -l "$H/registri/$NOME.tar"; tar -tf "$H/registri/$NOME.tar" | wc -l
