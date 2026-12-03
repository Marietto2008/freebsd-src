#!/bin/sh
# riavvia_g4.sh IMMAGINE ETICHETTA -- dall'host: shutdown -r della VM h2uefi (bhyve esce al reboot), la rilancia con
# g4.sh, aspetta ssh e stampa le righe del loader e del kernel di questo avvio (anche in registri/p5-.../avvio-ETICHETTA.txt).
set -u
IMG=${1:?immagine}; ET=${2:?etichetta}
B=/mnt/linuxulator2/vm/hammer2/banco
R=/mnt/linuxulator2/vm/hammer2/registri/p5-20261201
C=$(ls -t /mnt/linuxulator2/vm/hammer2/registri/g4-console-*.log | head -1)
ip() { arp -an | grep -i '58:9c:fc:00:26:01' | sed -n 's/.*(\([0-9.]*\)).*/\1/p' | head -1; }
G1_IP=$(ip) G1_ALIAS=h2uefi sh $B/ssh-g1.sh 'shutdown -r now' >/dev/null 2>&1
T0=$(date +%s); until sh $B/g4.sh stato | grep -q 'senza bhyve\|spenta' || [ $(( $(date +%s) - T0 )) -gt 120 ]; do sleep 3; done
C0=$(sudo -n wc -c "$C" | awk '{print $1}')
sh $B/g4.sh uccidi >/dev/null; sh $B/g4.sh avvia "$IMG" >/dev/null
T0=$(date +%s); until G1_IP=$(ip) G1_ALIAS=h2uefi sh $B/ssh-g1.sh true 2>/dev/null; do
	[ $(( $(date +%s) - T0 )) -lt 300 ] || { echo "niente ssh in 300 s"; break; }; sleep 5
done
sudo -n tail -c +$((C0 + 1)) "$C" | tr -d '\r' | sed 's/\x1b\[[0-9;?]*[a-zA-Z]//g' |
    grep -a 'Reading loader env\|currdev to hammer2\|hammer2:\|Trying to mount\|can.t load\|panic' >| "$R/avvio-$ET.txt"
cat "$R/avvio-$ET.txt"
