#!/bin/sh
# g1.sh -- G1: VM h2radice con la RADICE su HAMMER2. bhyveload -h <cartella di boot> (kernel e loader.conf presi
# dall'host: il loader non legge ancora HAMMER2, quello e' G4), vfs.root.mountfrom="hammer2:/dev/vtbd0p1@ROOT" e
# nessuna opzione; un solo disco, il volume HAMMER2 (vtbd0). Console nmdm25 registrata (la 20 e' di GTA6-XBOX), rete su tap16 (la stessa di
# h2prova: mai le due insieme).
#
#   sh g1.sh avvia <immagine> <cartella di boot>
#   sh g1.sh spegni | uccidi | stato
# Variabili: CPU (4), MEM (4G).
set -eu
H=/mnt/linuxulator2/vm/hammer2
NOME=h2radice
CPU=${CPU:-4}
MEM=${MEM:-4G}
TAP=tap16
MAC=58:9c:fc:00:20:01
CONS_A=/dev/nmdm25A
CONS_B=/dev/nmdm25B
REG=$H/registri
pid_bhyve() { pgrep -f "bhyve(: | .* )$NOME( |\$)" | head -1; }
distruggi() { sudo -n bhyvectl --destroy --vm="$NOME" >/dev/null 2>&1 || true; }
case "${1:-}" in
stato)
	if [ -n "$(pid_bhyve)" ]; then echo "$NOME gira (pid $(pid_bhyve))"
	elif [ -e "/dev/vmm/$NOME" ]; then echo "$NOME: istanza presente senza bhyve"
	else echo "$NOME spenta"; fi; exit 0 ;;
spegni)
	p=$(pid_bhyve); [ -n "$p" ] || { echo "$NOME non gira"; distruggi; exit 0; }
	sudo -n kill -TERM "$p"; T0=$(date +%s)
	while [ -n "$(pid_bhyve)" ] && [ $(( $(date +%s) - T0 )) -lt 180 ]; do sleep 2; done
	[ -z "$(pid_bhyve)" ] || { echo "ancora viva dopo 180 s"; exit 1; }
	distruggi; echo "$NOME spenta"; exit 0 ;;
uccidi) distruggi; echo "$NOME distrutta"; exit 0 ;;
avvia) ;;
*) sed -n '2,9p' "$0"; exit 2 ;;
esac
IMG=${2:?immagine}; BOOT=${3:?cartella di boot}
[ -f "$IMG" ] || { echo "manca $IMG"; exit 1; }
[ -f "$BOOT/boot/kernel/kernel" ] || { echo "manca $BOOT/boot/kernel/kernel"; exit 1; }
[ -z "$(pid_bhyve)" ] || { echo "$NOME gira gia'"; exit 1; }
[ -z "$(pgrep -f 'bhyve(: | .* )h2prova( |$)')" ] || { echo "h2prova usa $TAP: spegnerla prima"; exit 1; }
kldstat -q -m nmdm || sudo -n kldload nmdm
TS=$(date +%Y%m%d-%H%M%S)
# un solo lettore, e con l'eco gia' spento prima che bhyveload apra il lato A (29/11): l'apertura di B aspetta A,
# stty -f sul lato A (apertura non bloccante) la sblocca; il lettore crea PRONTO dopo stty raw -echo.
# 29/11: nmdm20 aveva gia' un lettore di un ALTRO progetto e g1.sh lo riusava: ora se qualcuno tiene aperto uno dei
# due lati la VM non parte (l'unico lettore ammesso e' quello aperto da questo script, che resta tra un avvio e l'altro)
LETT=$REG/.g1-lettore.pid
altri=$(sudo -n fstat "$CONS_A" "$CONS_B" 2>/dev/null | awk 'NR>1 {print $3}' | sort -u | grep -vx "$(cat "$LETT" 2>/dev/null || echo nessuno)" || true)
[ -z "$altri" ] || { echo "la console $CONS_B e' gia' aperta da pid $altri (non miei): non avvio"; exit 1; }
if ! sudo -n fstat "$CONS_B" 2>/dev/null | grep -q nmdm25B; then
	PRONTO=$REG/.g1-console-pronto.$TS
	sudo -n daemon -o "$REG/g1-console-$TS.log" /bin/sh -c "exec < $CONS_B; stty raw -echo; echo \$\$ > $LETT; : > $PRONTO; exec cat"
	i=0; until [ -e "$PRONTO" ]; do
		i=$((i + 1)); [ $i -le 100 ] || { echo "il lettore della console non e' pronto: non avvio"; exit 1; }
		sudo -n stty -f "$CONS_A" -a > /dev/null 2>&1 || true; sleep 0.1
	done
fi
sudo -n stty -f "$CONS_B" -a | grep -q -- ' -echo ' || { echo "eco della console acceso: non avvio"; exit 1; }
distruggi
sudo -n bhyveload -m "$MEM" -h "$BOOT" -c "$CONS_A" "$NOME" </dev/null >/dev/null 2>&1
sudo -n daemon -o "$REG/g1-bhyve-$TS.log" bhyve -c "$CPU" -m "$MEM" -H -A \
	-s 0,hostbridge -s 3,virtio-blk,"$IMG" -s 4,virtio-net,"$TAP",mac="$MAC" -s 31,lpc \
	-l com1,"$CONS_A" "$NOME" </dev/null >/dev/null 2>&1
echo "$NOME avviata"
