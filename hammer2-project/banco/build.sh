#!/bin/sh
# build.sh -- progetto HAMMER2 radice (FreeBSD 16-CURRENT, amd64): buildworld e buildkernel dell'albero del progetto,
# isolati dalla configurazione dell'host (src.conf e make.conf del progetto, oggetti in obj/ del progetto).
#
#   sh build.sh world            buildworld
#   sh build.sh kernel [CONF]    buildkernel (default CONF=HAMMER2, da banco/conf; GENERIC viene da sys/amd64/conf)
#   sh build.sh tutto [CONF]     world poi kernel
#
# Variabili: NO_CLEAN=1 (buildkernel incrementale), JOBS (default: CPU meno 2), H (radice del progetto, default /mnt/linuxulator2/vm/hammer2).
set -eu
H=${H:-/mnt/linuxulator2/vm/hammer2}
SRC=$H/src
# Guardia (21/11/2026: la prima build ha riempito il disco radice dell'host, perche' /mnt/linuxulator2 e' una
# cartella della radice UFS e solo le sue sottocartelle sono dataset ZFS): mai sul filesystem della radice, e
# almeno MIN_GB liberi.
MIN_GB=${MIN_GB:-100}
[ "$(df "$H" | awk 'NR==2 {print $6}')" != / ] || { echo "ERRORE: $H sta sul filesystem della radice"; exit 1; }
[ "$(df -k "$H" | awk 'NR==2 {print int($4/1048576)}')" -ge "$MIN_GB" ] || { echo "ERRORE: meno di $MIN_GB GB liberi in $H"; exit 1; }
JOBS=${JOBS:-$(( $(sysctl -n hw.ncpu) - 2 ))}
CONF=${2:-HAMMER2}
REG=$H/registri
mkdir -p "$H/obj" "$REG"

# configurazione del progetto, non quella dell'host
SRCCONF_FILE=$H/banco/src.conf
[ -f "$SRCCONF_FILE" ] || printf '# src.conf del progetto HAMMER2 (vuoto: valori di default del main)\n' > "$SRCCONF_FILE"
export MAKEOBJDIRPREFIX=$H/obj
export SRCCONF=$SRCCONF_FILE
export __MAKE_CONF=/dev/null
export SRC_ENV_CONF=/dev/null

kconfdir() {
	if [ -f "$H/banco/conf/$1" ]; then echo "$H/banco/conf"; else echo "$SRC/sys/amd64/conf"; fi
}

world() {
	TS=$(date +%Y%m%d-%H%M%S)
	echo "buildworld -j$JOBS: $REG/buildworld-$TS.log"
	nice -n 15 make -C "$SRC" -j"$JOBS" buildworld ${NO_CLEAN:+-DNO_CLEAN} > "$REG/buildworld-$TS.log" 2>&1 || { tail -40 "$REG/buildworld-$TS.log"; echo "buildworld FALLITO"; exit 1; }
	echo "buildworld riuscito"
}

kernel() {
	TS=$(date +%Y%m%d-%H%M%S)
	echo "buildkernel $CONF -j$JOBS: $REG/buildkernel-$CONF-$TS.log"
	nice -n 15 make -C "$SRC" -j"$JOBS" buildkernel ${NO_CLEAN:+-DNO_KERNELCLEAN} KERNCONF="$CONF" KERNCONFDIR="$(kconfdir "$CONF")" \
		> "$REG/buildkernel-$CONF-$TS.log" 2>&1 || { tail -40 "$REG/buildkernel-$CONF-$TS.log"; echo "buildkernel FALLITO"; exit 1; }
	echo "buildkernel $CONF riuscito"
}

case "${1:-}" in
world) world ;;
kernel) kernel ;;
tutto) world; kernel ;;
*) sed -n '2,9p' "$0"; exit 2 ;;
esac
