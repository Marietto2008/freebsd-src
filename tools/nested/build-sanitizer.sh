#!/bin/sh
# build-sanitizer.sh -- builds the NESTED-KASAN and NESTED-KMSAN kernels (with vmm-restore.ko) of this tree,
# isolated from the host's make.conf and src.conf, and packs each one as a tar of /boot/<name>.
#   sh tools/nested/build-sanitizer.sh [OBJDIR]       default OBJDIR: ../obj-sanitizer next to the source tree
# Variables: JOBS (default: number of CPUs).
#
# Uso: nella VM L1 (16-CURRENT, con VMX annidato) scompattare in /boot e avviare una volta sola con
#   nextboot -k kernel.nested-kasan
# Con debug.kasan.panic_on_violation=1 (predefinito) ogni rapporto e' un panic con la pila in console.
set -eu
SRC=$(cd "$(dirname "$0")/../.." && pwd)
OBJ=${1:-$SRC/../obj-sanitizer}
JOBS=${JOBS:-$(sysctl -n hw.ncpu)}
mkdir -p "$OBJ/log" "$OBJ/out"
export MAKEOBJDIRPREFIX=$OBJ __MAKE_CONF=/dev/null SRCCONF=/dev/null SRC_ENV_CONF=/dev/null
make -C "$SRC" -j"$JOBS" kernel-toolchain > "$OBJ/log/kernel-toolchain.log" 2>&1
for S in KASAN KMSAN; do
	n=kernel.nested-$(echo $S | tr A-Z a-z)
	make -C "$SRC" -j"$JOBS" buildkernel KERNCONF=NESTED-$S > "$OBJ/log/buildkernel-$S.log" 2>&1
	make -C "$SRC" -DNO_ROOT DESTDIR="$OBJ/staging-$n" installkernel KERNCONF=NESTED-$S INSTKERNNAME=$n \
		> "$OBJ/log/installkernel-$S.log" 2>&1
	tar -C "$OBJ/staging-$n/boot" -cf "$OBJ/out/$n.tar" "$n"
	echo "$n: $OBJ/out/$n.tar  kernel sha256 $(sha256 -q "$OBJ/staging-$n/boot/$n/kernel")"
done
