#!/bin/sh
# copia-kernel-dir.sh NOME -- dall'host: aspetta ssh della VM di prova, copia registri/NOME.tar e g0/installa-dir.sh
# in /root della VM ed esegue installa-dir.sh NOME. Poi, nella VM:  nextboot -k NOME  e riavvio.
set -eu
B=/mnt/linuxulator2/vm/hammer2/banco
R=/mnt/linuxulator2/vm/hammer2/registri
N=${1:?nome}
IP=${VM_IP:-$(cat $B/vm-ip 2>/dev/null)}; IP=${IP:-192.0.2.60}
T0=$(date +%s)
until sh $B/ssh-vm.sh true 2>/dev/null; do
	[ $(( $(date +%s) - T0 )) -lt 300 ] || { echo "niente ssh in 300 s"; exit 1; }
	sleep 5
done
SO="-o UserKnownHostsFile=$B/known_hosts -o HostKeyAlias=h2prova -o BatchMode=yes"
scp -q $SO "$R/$N.tar" "$B/g0/installa-dir.sh" "root@$IP:/root/"
sh $B/ssh-vm.sh sh /root/installa-dir.sh "$N"
echo "sha256 sull'host: $(tar -xOf "$R/$N.tar" "$N/kernel" | sha256 -q)"
