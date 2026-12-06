#!/bin/sh
# qemu_bios.sh -- E3: avvio BIOS (SeaBIOS) di un disco con gpthammer2boot, in QEMU con l'acceleratore bhyve
# (bhyve non ha un BIOS). QEMU e i suoi dati (BIOS, mappe della tastiera) vengono dallo stage del 05/12.
#
#   sh qemu_bios.sh avvia <disco> [<disco2>]     sh qemu_bios.sh spegni | stato
#
# Console seriale: tcp 127.0.0.1:4560 (un client alla volta; tutto finisce anche in registri/qemu-bios-<ora>.log),
# schermo: VNC 127.0.0.1:5940 (tastiera con banco/rfb_tasti.py --porta 5940), monitor: tcp 127.0.0.1:4561.
# Variabili: ACCEL (bhyve; tcg se l'acceleratore non va), MEM (4G), CPU (2), QEMU_EXTRA (opzioni in piu', es. -d int). Un <disco> puo' essere /dev/ada2
# (solo con il seriale dell'Hitachi, come g4.sh).   [claude 06/12/2026]
set -eu
H=/mnt/linuxulator2/vm/hammer2
ST=/mnt/linuxulator2/vm/wsl2/fbsd/stage/20261205-214658
QEMU=$ST/bin/qemu-system-x86_64
DATI=$ST/share/qemu
REG=$H/registri/estensioni-20261206
NOME=h2bios
pidq() { pgrep -f "qemu-system-x86_64 -name $NOME" | head -1; }
case "${1:-}" in
stato) p=$(pidq); [ -n "$p" ] && echo "$NOME gira (pid $p)" || echo "$NOME spenta"; exit 0 ;;
spegni)
	p=$(pidq); [ -n "$p" ] || { echo "$NOME non gira"; exit 0; }
	printf 'quit\n' | nc -N 127.0.0.1 4561 >/dev/null 2>&1 || sudo -n kill "$p"
	echo "$NOME spenta"; exit 0 ;;
avvia) ;;
*) sed -n '2,10p' "$0"; exit 2 ;;
esac
SERIALE_PROVA=<DISK-IDENT>
disco_ok() {
	if [ -f "$1" ]; then return 0; fi
	[ "$1" = /dev/ada2 ] || { echo "$1: solo file o /dev/ada2"; return 1; }
	s=$(diskinfo -v "$1" 2>/dev/null | awk '/Disk ident/ {print $1}')
	[ "$s" = "$SERIALE_PROVA" ] || { echo "$1 ha il seriale '$s', non $SERIALE_PROVA"; return 1; }
}
# cache=none (O_DIRECT) solo per il disco fisico: le immagini di mkimg non sono multiple di 4096 e QEMU le rifiuta
cache() { [ -c "$1" ] && echo ",cache=none" || true; }
D1=${2:?disco}; disco_ok "$D1" || exit 1
DRV="-drive file=$D1,format=raw,if=none,id=d1$(cache "$D1") -device virtio-blk-pci,drive=d1,bootindex=1"
if [ -n "${3:-}" ]; then
	disco_ok "$3" || exit 1
	DRV="$DRV -drive file=$3,format=raw,if=none,id=d2$(cache "$3") -device virtio-blk-pci,drive=d2"
fi
[ -z "$(pidq)" ] || { echo "$NOME gira gia'"; exit 1; }
TS=$(date +%Y%m%d-%H%M%S)
LOG=$REG/qemu-bios-$TS.log
sudo -n daemon -o "$REG/qemu-bios-$TS.stderr" "$QEMU" -name "$NOME" -L "$DATI" -accel "${ACCEL:-bhyve}" \
	-machine pc -cpu Skylake-Client-v4 -m "${MEM:-4G}" -smp "${CPU:-2}" $DRV \
	${RETE_QEMU--netdev user,id=n0 -device e1000,netdev=n0} -vga std -vnc 127.0.0.1:40 \
	-chardev socket,id=s0,host=127.0.0.1,port=4560,server=on,wait=off,logfile="$LOG" -serial chardev:s0 \
	-monitor tcp:127.0.0.1:4561,server,nowait -no-reboot ${QEMU_EXTRA:-} </dev/null >/dev/null 2>&1
echo "$NOME avviata, console in $LOG"
