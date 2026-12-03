#!/bin/sh
# vm.sh -- progetto HAMMER2 radice: VM di prova con bhyveload + bhyve diretti (niente vm-bhyve), da utente con sudo -n.
#
#   sh vm.sh avvia <immagine> [disco ...]                avvia la VM (dischi in piu': vtbd1, vtbd2, ...)
#   (per un altro kernel, una volta sola: nella VM  nextboot -k kernel.generic  poi riavvio. bhyveload -e kernel=...
#   non basta: /boot/defaults/loader.conf, letto dopo, lo rimette a "kernel".)
#   sh vm.sh spegni                                       spegnimento ACPI, poi distrugge l'istanza
#   sh vm.sh uccidi                                       bhyvectl --destroy subito (crash simulato)
#   sh vm.sh stato
#
# Console: /dev/nmdm18A (loader e kernel), lato B registrato in registri/vm-console-<data>.log.
# Rete: virtio-net su tap16, MAC 58:9c:fc:00:18:01 (DHCP; indirizzo: arp -an | grep 58:9c:fc:00:18:01).
# Variabili: NOME (default h2prova), CPU (4), MEM (8G), LENV (variabili per il loader, es. "kern.nbuf=2048").
set -eu
H=${H:-/mnt/linuxulator2/vm/hammer2}
NOME=${NOME:-h2prova}
CPU=${CPU:-4}
MEM=${MEM:-8G}
TAP=tap16
MAC=58:9c:fc:00:18:01
CONS_A=/dev/nmdm18A
CONS_B=/dev/nmdm18B
REG=$H/registri
mkdir -p "$REG"

pid_bhyve() { pgrep -f "bhyve(: | .* )$NOME( |\$)" | head -1; }

distruggi() { sudo -n bhyvectl --destroy --vm="$NOME" >/dev/null 2>&1 || true; }

case "${1:-}" in
stato)
	if [ -n "$(pid_bhyve)" ]; then echo "$NOME gira (pid $(pid_bhyve))"
	elif [ -e "/dev/vmm/$NOME" ]; then echo "$NOME: istanza presente senza bhyve"
	else echo "$NOME spenta"; fi
	exit 0 ;;
spegni)
	p=$(pid_bhyve); [ -n "$p" ] || { echo "$NOME non gira"; distruggi; exit 0; }
	sudo -n kill -TERM "$p"
	T0=$(date +%s)
	while [ -n "$(pid_bhyve)" ] && [ $(( $(date +%s) - T0 )) -lt 120 ]; do sleep 2; done
	[ -z "$(pid_bhyve)" ] || { echo "ancora viva dopo 120 s"; exit 1; }
	distruggi; echo "$NOME spenta"; exit 0 ;;
uccidi)
	distruggi; echo "$NOME distrutta (bhyvectl --destroy)"; exit 0 ;;
avvia) ;;
*) sed -n '2,12p' "$0"; exit 2 ;;
esac

IMG=${2:?immagine}
shift 2
[ -f "$IMG" ] || { echo "manca $IMG"; exit 1; }
DISCHI=; SLOT=3
for d in "$@"; do
	[ -f "$d" ] || { echo "manca il disco $d"; exit 1; }
	DISCHI="$DISCHI -s $SLOT,virtio-blk,$d"; SLOT=$((SLOT + 1))
done
[ -z "$(pid_bhyve)" ] || { echo "$NOME gira gia'"; exit 1; }
ifconfig "$TAP" >/dev/null 2>&1 || { echo "manca $TAP"; exit 1; }
distruggi
kldstat -q -m nmdm || sudo -n kldload nmdm

TS=$(date +%Y%m%d-%H%M%S)
# un solo lettore sul lato B della console
if ! sudo -n fstat "$CONS_B" 2>/dev/null | grep -q nmdm18B; then
	sudo -n daemon -o "$REG/vm-console-$TS.log" /bin/sh -c "exec < $CONS_B; stty raw -echo; exec cat"
	# ⚠ 29/11: qui la corsa sull'eco della nmdm esiste solo al primo avvio (il lettore resta aperto). Un'attesa
	# di -echo con stty -f si BLOCCA (l'apertura di B aspetta il lato A): vedi nested-san/lettore-console.py.
fi
sudo -n chmod 644 "$REG/vm-console-$TS.log" 2>/dev/null || true

echo "bhyveload, poi bhyve; console $REG/vm-console-$TS.log"
LE=; [ -n "${LENV:-}" ] && LE="-e $LENV"
sudo -n bhyveload -m "$MEM" $LE -d "$IMG" -c "$CONS_A" "$NOME"
sudo -n daemon -o "$REG/vm-bhyve-$TS.log" bhyve -c "$CPU" -m "$MEM" -H -A \
	-s 0,hostbridge \
	-s 2,virtio-blk,"$IMG" \
	$DISCHI \
	-s 10,virtio-net,"$TAP",mac="$MAC" \
	-s 31,lpc \
	-l com1,"$CONS_A" \
	"$NOME"
echo "$NOME avviata"
