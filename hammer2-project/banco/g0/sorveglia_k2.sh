#!/bin/sh
# sorveglia_k2.sh -- dall'host: aspetta la fine di fsx e stress2 nella VM (righe FINE), oppure si ferma subito se in
# console compare un panic/ASan/MSan/KDB o se la VM non risponde a ssh per 10 controlli di fila (sotto KASAN il carico arriva a 10).
C=/mnt/linuxulator2/vm/hammer2/registri/vm-console-20261126-153723.log
S=/mnt/linuxulator2/vm/hammer2/banco/ssh-vm.sh
C0=$(sudo -n wc -c < $C); muti=0
while :; do
	p=$(sudo -n tail -c +$((C0 + 1)) $C | tr -d '\r' | grep -E -m3 'panic|ASan|MSan|KDB: enter|^db>')
	[ -n "$p" ] && { echo "STOP console: $p"; exit 1; }
	# il comando remoto finisce sempre con true: solo ssh stesso rende 255 (collegamento fallito)
	f=$(sh $S 'for f in $(ls -t /root/g0/fsx-*.log | head -1) $(ls -t /root/g0/stress2-*.log | head -1); do grep -h "^FINE" $f; done; true' </dev/null 2>/dev/null)
	if [ $? -eq 255 ]; then muti=$((muti + 1)); [ $muti -ge 10 ] && { echo "STOP: VM muta"; exit 1; }; else muti=0; fi
	[ "$(echo "$f" | grep -c FINE)" -ge 2 ] && { echo "FINE: $(echo $f)"; exit 0; }
	sleep 60
done
