#!/bin/sh
# dfly.sh -- interop (brief 5.2): VM h2dfly con DragonFly BSD 6.4.2 dal CD live (UEFI di bhyve), le immagini HAMMER2
# di prova come dischi AHCI (in DragonFly: da0, da1, ...), console nmdm27 registrata, framebuffer su localhost:5927
# (visore «vncviewer localhost:27»), NIENTE rete (i dati passano solo dai dischi). Derivato da g4.sh.  [claude 03/12/2026]
#
#   sh dfly.sh avvia <immagine> [<immagine> ...]
#   sh dfly.sh spegni | uccidi | stato
#   sh dfly.sh scrivi '<testo>'      manda il testo e un a capo alla console (lato B di nmdm27)
#   sh dfly.sh esegui '<comando>' [s]  lo esegue nella shell /bin/sh della VM, ne stampa l'output e rc
set -eu
H=/mnt/linuxulator2/vm/hammer2
NOME=h2dfly
CPU=${CPU:-2}
MEM=${MEM:-4G}
ISO=${ISO:-$H/vendor/dragonfly-iso/dfly-x86_64-6.4.2_REL.iso}
CONS_A=/dev/nmdm27A
CONS_B=/dev/nmdm27B
REG=$H/registri/interop-20261203
FW=/usr/local/share/uefi-firmware
VARS=$REG/h2dfly.uefi-vars
pid_bhyve() { pgrep -f "bhyve(: | .* )$NOME( |\$)" | head -1; }
# manda <testo>: alla console a pezzi da 48 byte, poi un a capo. Tutto in un colpo la seriale emulata va in overflow
# («sio0: interrupt-level buffer overflows») e la riga arriva mutilata (03/12/2026).
manda() {
	# l'echo finale: senza a capo l'ultimo pezzo di fold non arriva a read e va perso
	{ printf '%s' "$1" | fold -b -w 48; echo; } | while IFS= read -r pezzo; do
		printf '%s' "$pezzo" | sudo -n tee "$CONS_B" > /dev/null
		sleep 0.1
	done
	printf '\r' | sudo -n tee "$CONS_B" > /dev/null
}
distruggi() { sudo -n bhyvectl --destroy --vm="$NOME" >/dev/null 2>&1 || true; }
case "${1:-}" in
stato)
	if [ -n "$(pid_bhyve)" ]; then echo "$NOME gira (pid $(pid_bhyve))"; else echo "$NOME spenta"; fi; exit 0 ;;
spegni)
	p=$(pid_bhyve); [ -n "$p" ] || { echo "$NOME non gira"; distruggi; exit 0; }
	sudo -n kill -TERM "$p"; T0=$(date +%s)
	while [ -n "$(pid_bhyve)" ] && [ $(( $(date +%s) - T0 )) -lt 120 ]; do sleep 2; done
	distruggi; echo "$NOME spenta"; exit 0 ;;
uccidi) distruggi; echo "$NOME distrutta"; exit 0 ;;
scrivi)
	manda "${2:?testo}"; exit 0 ;;
esegui)		# esegui '<comando sh>' [secondi]: lo manda alla shell /bin/sh della VM e stampa solo il suo output
	L=$(ls -t "$REG"/dfly-console-*.log | head -1)
	segno="FINE-$(date +%s)-$$"
	N=$(sudo -n stat -f %z "$L")
	manda "${2:?comando}; echo $segno rc=\$?"
	t=0
	until sudo -n tail -c +$((N + 1)) "$L" | LC_ALL=C tr -d '\r' | LC_ALL=C grep -a -q "^$segno rc="; do
		sleep 1; t=$((t + 1)); [ $t -lt "${3:-120}" ] || { echo "(nessuna fine dopo ${3:-120} s)"; break; }
	done
	sudo -n tail -c +$((N + 1)) "$L" | LC_ALL=C tr -d '\r' | LC_ALL=C sed 's/\x1b\[[0-9;=?]*[A-Za-z]//g' |
	    LC_ALL=C awk -v s="$segno" 'NR == 1 {next} index($0, s " rc=") == 1 {print; exit} {print}'
	exit 0 ;;
avvia) shift ;;
*) sed -n '2,10p' "$0"; exit 2 ;;
esac
[ $# -ge 1 ] || { echo "serve almeno un'immagine"; exit 1; }
[ -f "$ISO" ] || { echo "manca $ISO"; exit 1; }
[ -z "$(pid_bhyve)" ] || { echo "$NOME gira gia'"; exit 1; }
mkdir -p "$REG"
[ -f "$VARS" ] || cp "$FW/BHYVE_UEFI_VARS.fd" "$VARS"
AHCI="cd:$ISO"
for i in "$@"; do
	[ -f "$i" ] || { echo "manca $i"; exit 1; }
	AHCI="$AHCI,hd:$i"
done
kldstat -q -m nmdm || sudo -n kldload nmdm
TS=$(date +%Y%m%d-%H%M%S)
# come g4.sh: un solo lettore della console, con l'eco spento prima che bhyve apra il lato A
LETT=$REG/.dfly-lettore.pid
altri=$(sudo -n fstat "$CONS_A" "$CONS_B" 2>/dev/null | awk 'NR>1 {print $3}' | sort -u | grep -vx "$(cat "$LETT" 2>/dev/null || echo nessuno)" || true)
[ -z "$altri" ] || { echo "la console $CONS_B e' gia' aperta da pid $altri (non miei): non avvio"; exit 1; }
if ! sudo -n fstat "$CONS_B" 2>/dev/null | grep -q nmdm27B; then
	PRONTO=$REG/.dfly-console-pronto.$TS
	sudo -n daemon -o "$REG/dfly-console-$TS.log" /bin/sh -c "exec < $CONS_B; stty raw -echo; echo \$\$ > $LETT; : > $PRONTO; exec cat"
	i=0; until [ -e "$PRONTO" ]; do
		i=$((i + 1)); [ $i -le 100 ] || { echo "il lettore della console non e' pronto: non avvio"; exit 1; }
		sudo -n stty -f "$CONS_A" -a > /dev/null 2>&1 || true; sleep 0.1
	done
fi
sudo -n stty -f "$CONS_B" -a | grep -q -- ' -echo ' || { echo "eco della console acceso: non avvio"; exit 1; }
distruggi
sudo -n daemon -o "$REG/dfly-bhyve-$TS.log" bhyve -c "$CPU" -m "$MEM" -H -w \
	-s 0,hostbridge -s 3,ahci,"$AHCI" -s 31,lpc \
	-s 29,fbuf,tcp=127.0.0.1:5927,w=1024,h=768 -s 30,xhci,tablet \
	-l com1,"$CONS_A" -l bootrom,"$FW/BHYVE_UEFI_CODE.fd","$VARS" "$NOME" </dev/null >/dev/null 2>&1
echo "$NOME avviata (console $REG/dfly-console-$TS.log, VNC localhost:27)"
