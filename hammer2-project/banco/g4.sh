#!/bin/sh
# g4.sh -- G4 (P4): VM h2uefi con avvio UEFI NATIVO: firmware EDK2 di bhyve (BHYVE_UEFI_CODE.fd + una copia privata
# delle variabili), il disco GPT con l'ESP (loader.efi) e la partizione HAMMER2: niente bhyveload, niente cartella
# di boot. Console nmdm26 registrata (20 = GTA6-XBOX, 25 = h2radice), rete su tap16 (come h2prova e h2radice: mai
# insieme). Derivato da g1.sh.   [claude 30/11/2026]
#
#   sh g4.sh avvia <immagine>
#   sh g4.sh spegni | uccidi | stato
# Variabili: CPU (4), MEM (4G), RETE (si'; RETE=no = niente virtio-net, quindi nessun conflitto sulla tap16),
# VNC (porta del framebuffer, solo su localhost; default 5926: visore «vncviewer localhost:26»),
# DISCO2 (un secondo disco virtio-blk, vtbd1 nella VM; P6 tappa 3: l'immagine scritta da makefs/h2u),
# DISCO3/DISCO4 (vtbd2/vtbd3), NOCACHE=1 (dischi aggiuntivi con O_DIRECT sull'host).
# 06/12: <immagine> e DISCO2-4 possono essere il disco FISICO di prova, solo /dev/ada2 con il seriale
# <DISK-IDENT> (Hitachi, dato dall'utente); qualunque altro dispositivo viene rifiutato. Con un dispositivo
# le variabili UEFI stanno in registri/<nome>.uefi-vars (VARS= per sceglierne altre).   [claude]
set -eu
H=/mnt/linuxulator2/vm/hammer2
NOME=h2uefi
CPU=${CPU:-4}
MEM=${MEM:-4G}
TAP=tap16
MAC=58:9c:fc:00:26:01
CONS_A=/dev/nmdm26A
CONS_B=/dev/nmdm26B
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
IMG=${2:?immagine}
SERIALE_PROVA=<DISK-IDENT>
disco_ok() {	# file regolare, oppure il disco fisico di prova controllato per seriale
	if [ -f "$1" ]; then return 0; fi
	[ -c "$1" ] || { echo "manca $1"; return 1; }
	case "$1" in /dev/ada2) ;; *) echo "$1: solo /dev/ada2 e' ammesso come disco fisico"; return 1;; esac
	s=$(diskinfo -v "$1" 2>/dev/null | awk '/Disk ident/ {print $1}')
	[ "$s" = "$SERIALE_PROVA" ] || { echo "$1 ha il seriale '$s', non $SERIALE_PROVA: non lo uso"; return 1; }
}
disco_ok "$IMG" || exit 1
# il disco fisico porta nella VM il suo seriale vero (diskinfo -v lo mostra, cifra_disco.sh lo controlla)
seriale() { [ -c "$1" ] && echo ",ser=$SERIALE_PROVA" || true; }
FW=/usr/local/share/uefi-firmware
if [ -c "$IMG" ]; then VARS=${VARS:-$REG/${IMG##*/}.uefi-vars}
else VARS=${VARS:-$IMG.uefi-vars}; fi	# variabili UEFI della VM, accanto all'immagine
[ -f "$VARS" ] || cp "$FW/BHYVE_UEFI_VARS.fd" "$VARS"
[ -z "$(pid_bhyve)" ] || { echo "$NOME gira gia'"; exit 1; }
NET="-s 4,virtio-net,$TAP,mac=$MAC"
D2=""
if [ -n "${DISCO2:-}" ]; then
	disco_ok "$DISCO2" || exit 1
	D2="-s 5,virtio-blk,$DISCO2${NOCACHE:+,nocache}$(seriale "$DISCO2")"
fi
# DISCO3, DISCO4: altri due dischi (vtbd2, vtbd3) per il confronto delle prestazioni; NOCACHE=1 li apre tutti
# (DISCO2 compreso) con O_DIRECT, senza la cache dell'host.   [claude 03/12/2026]
for n in 3 4; do
	eval "d=\${DISCO$n:-}"
	[ -n "$d" ] || continue
	disco_ok "$d" || exit 1
	D2="$D2 -s $((n + 3)),virtio-blk,$d${NOCACHE:+,nocache}$(seriale "$d")"
done
if [ "${RETE:-si}" = no ]; then
	NET=""
else
	[ -z "$(pgrep -f 'bhyve(: | .* )h2prova( |$)')" ] || { echo "h2prova usa $TAP: spegnerla prima"; exit 1; }
	[ -z "$(pgrep -f 'bhyve(: | .* )h2radice( |$)')" ] || { echo "h2radice usa $TAP: spegnerla prima"; exit 1; }
fi
kldstat -q -m nmdm || sudo -n kldload nmdm
TS=$(date +%Y%m%d-%H%M%S)
# un solo lettore, e con l'eco gia' spento prima che bhyveload apra il lato A (29/11): l'apertura di B aspetta A,
# stty -f sul lato A (apertura non bloccante) la sblocca; il lettore crea PRONTO dopo stty raw -echo.
# 29/11: nmdm20 aveva gia' un lettore di un ALTRO progetto e g1.sh lo riusava: ora se qualcuno tiene aperto uno dei
# due lati la VM non parte (l'unico lettore ammesso e' quello aperto da questo script, che resta tra un avvio e l'altro)
LETT=$REG/.g4-lettore.pid
altri=$(sudo -n fstat "$CONS_A" "$CONS_B" 2>/dev/null | awk 'NR>1 {print $3}' | sort -u | grep -vx "$(cat "$LETT" 2>/dev/null || echo nessuno)" || true)
[ -z "$altri" ] || { echo "la console $CONS_B e' gia' aperta da pid $altri (non miei): non avvio"; exit 1; }
if ! sudo -n fstat "$CONS_B" 2>/dev/null | grep -q nmdm26B; then
	PRONTO=$REG/.g4-console-pronto.$TS
	sudo -n daemon -o "$REG/g4-console-$TS.log" /bin/sh -c "exec < $CONS_B; stty raw -echo; echo \$\$ > $LETT; : > $PRONTO; exec cat"
	i=0; until [ -e "$PRONTO" ]; do
		i=$((i + 1)); [ $i -le 100 ] || { echo "il lettore della console non e' pronto: non avvio"; exit 1; }
		sudo -n stty -f "$CONS_A" -a > /dev/null 2>&1 || true; sleep 0.1
	done
fi
sudo -n stty -f "$CONS_B" -a | grep -q -- ' -echo ' || { echo "eco della console acceso: non avvio"; exit 1; }
distruggi
sudo -n daemon -o "$REG/g4-bhyve-$TS.log" bhyve -c "$CPU" -m "$MEM" -H -w \
	-s 0,hostbridge -s 3,virtio-blk,"$IMG$(seriale "$IMG")" $D2 $NET -s 31,lpc \
	-s 29,fbuf,tcp=127.0.0.1:"${VNC:-5926}",w=1024,h=768 -s 30,xhci,tablet \
	-l com1,"$CONS_A" -l bootrom,"$FW/BHYVE_UEFI_CODE.fd","$VARS" "$NOME" </dev/null >/dev/null 2>&1
echo "$NOME avviata"
