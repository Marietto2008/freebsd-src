#!/bin/sh
# v6_crash.sh GIRI -- V6, dall'host: activate prova/ROOT a ciclo dentro h2uefi, distruzione della VM dopo 3-12 s, nuovo
# avvio; poi loader.env, file della cartella, BE avviato. Righe «V6 <giro>: ...» in registri/p5-.../v6.txt.
set -u
N=${1:-20}
B=/mnt/linuxulator2/vm/hammer2/banco
R=/mnt/linuxulator2/vm/hammer2/registri/p5-20261201
IMG=/mnt/ada2p2/hammer2-prove/p5-uefi.img
C=$(ls -t /mnt/linuxulator2/vm/hammer2/registri/g4-console-*.log | head -1)
ip() { arp -an | grep -i '58:9c:fc:00:26:01' | sed -n 's/.*(\([0-9.]*\)).*/\1/p' | head -1; }
ssh_vm() { G1_IP=$(ip) G1_ALIAS=h2uefi sh $B/ssh-g1.sh "$@"; }
aspetta() { T0=$(date +%s); until ssh_vm true 2>/dev/null; do [ $(( $(date +%s) - T0 )) -lt 300 ] || return 1; sleep 3; done; }
i=1
while [ $i -le $N ]; do
	aspetta || { echo "V6 $i: STOP niente ssh" | tee -a $R/v6.txt; exit 1; }
	ssh_vm 'daemon -f /bin/sh -c "while :; do hammer2be activate prova >/dev/null; hammer2be activate ROOT >/dev/null; done"' </dev/null
	s=$(( 3 + $(jot -r 1 0 9) )); sleep $s
	C0=$(sudo -n wc -c "$C" | awk '{print $1}')
	sh $B/g4.sh uccidi >/dev/null; sh $B/g4.sh avvia "$IMG" >/dev/null
	aspetta || { echo "V6 $i: STOP niente ssh dopo il crash" | tee -a $R/v6.txt; exit 1; }
	be=$(sudo -n tail -c +$((C0 + 1)) "$C" | tr -d '\r' | grep -ao 'Trying to mount root from hammer2:[^ ]*' | tail -1 | sed 's/.*@//')
	env=$(ssh_vm 'cat /boot/efi/efi/freebsd/loader.env 2>&1 | tr "\n" "|"')
	ls=$(ssh_vm 'ls /boot/efi/efi/freebsd/ | tr "\n" " "')
	fsck=$(sudo -n tail -c +$((C0 + 1)) "$C" | tr -d '\r' | grep -a 'vtbd0p1' | grep -ai 'fsck\|FILE SYSTEM\|clean\|MARK' | tr '\n' ' ' | cut -c1-120)
	echo "V6 $i: crash dopo ${s}s | avviato $be | loader.env [$env] | file: $ls | fsck: ${fsck:-niente}" | tee -a $R/v6.txt
	i=$((i + 1))
done
