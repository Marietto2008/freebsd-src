#!/bin/sh
# tre giri del confronto, ordine ruotato
D=/root/prest/diario
echo "$(date "+%F %T") inizio, $(uname -v | cut -c1-50)" >> $D
for g in 1 2 3; do
	case $g in 1) ordine="h2 ufs zfs";; 2) ordine="ufs zfs h2";; 3) ordine="zfs h2 ufs";; esac
	for fs in $ordine; do
		echo "$(date "+%F %T") giro $g $fs" >> $D
		sh /root/prest.sh $fs $g >> $D 2>&1 || echo "$(date "+%F %T") ERRORE giro $g $fs rc=$?" >> $D
	done
done
echo "$(date "+%F %T") fine" >> $D
