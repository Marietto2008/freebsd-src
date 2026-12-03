#!/bin/sh
# riavvia_e_guarda.sh IMMAGINE ETICHETTA -- come riavvia_g4.sh, ma per un avvio che puo' NON arrivare a ssh: dopo il
# rilancio aspetta sulla console «can't load», «Trying to mount» o un panic (120 s), poi stampa le righe del loader.
# L'offset della console da cui partire resta in registri/p5-.../ETICHETTA-inizio.txt (per i passi successivi).
set -u
IMG=${1:?immagine}; ET=${2:?etichetta}
B=/mnt/linuxulator2/vm/hammer2/banco
R=/mnt/linuxulator2/vm/hammer2/registri/p5-20261201
C=$(ls -t /mnt/linuxulator2/vm/hammer2/registri/g4-console-*.log | head -1)
ip() { arp -an | grep -i '58:9c:fc:00:26:01' | sed -n 's/.*(\([0-9.]*\)).*/\1/p' | head -1; }
G1_IP=$(ip) G1_ALIAS=h2uefi sh $B/ssh-g1.sh 'shutdown -r now' >/dev/null 2>&1
T0=$(date +%s); until sh $B/g4.sh stato | grep -q 'senza bhyve\|spenta' || [ $(( $(date +%s) - T0 )) -gt 120 ]; do sleep 3; done
C0=$(sudo -n wc -c "$C" | awk '{print $1}'); echo "$C0" >| "$R/$ET-inizio.txt"
sh $B/g4.sh uccidi >/dev/null; sh $B/g4.sh avvia "$IMG" >/dev/null
T0=$(date +%s)
until sudo -n tail -c +$((C0 + 1)) "$C" | grep -aq "can't load\|Trying to mount\|panic"; do
	[ $(( $(date +%s) - T0 )) -lt 120 ] || { echo scaduto; break; }; sleep 3
done
sleep 5
sudo -n tail -c +$((C0 + 1)) "$C" | tr -d '\r' | sed 's/\x1b\[[0-9;?]*[a-zA-Z]//g' |
    grep -a "Reading loader env\|currdev to hammer2\|kernel\|load\|Trying" | cut -c1-200 | head -20
