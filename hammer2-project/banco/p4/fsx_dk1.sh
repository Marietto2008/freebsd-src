#!/bin/sh
# fsx_dk1.sh [MINUTI] -- D-K1, non regressione, dentro la VM h2prova: fsx per MINUTI (default 20) in ognuna di tre
# cartelle, UNA ALLA VOLTA (tre insieme riempiono 6 GB in un minuto: 30/11), su un volume md(4) nuovo, con bulkfree
# ogni 15 s come in G0: check none (riscrittura sul posto), lz4 + disabled (deduplicazione senza codice), lz4 +
# xxhash64 (default). Tutto dentro un daemon: ssh torna subito. Registri in /root/dk1-fsx-<ora>/; esito in esito.txt.
set -u
MIN=${1:-20}
G=/root/g0
TS=$(date +%Y%m%d-%H%M%S); L=/root/dk1-fsx-$TS; mkdir -p $L /var/dk1
cat > $L/corsa.sh <<FINE_CORSA
truncate -s 6g /var/dk1/fsx.img; u=\$(mdconfig -a -t vnode -f /var/dk1/fsx.img)
case "\$u" in md[0-9]*) ;; *) echo "mdconfig fallito" > $L/esito.txt; exit 1 ;; esac
newfs_hammer2 -L DATA /dev/\$u > /dev/null
mkdir -p /mnt/dk1fsx; mount -t hammer2 /dev/\$u@DATA /mnt/dk1fsx
( while :; do sleep 15; hammer2 bulkfree /mnt/dk1fsx > /dev/null 2>&1 || echo BULKFREE_ERRORE; done ) > $L/bulkfree.log 2>&1 &
B=\$!
for cfg in none:none lz4:disabled lz4:xxhash64; do
	c=\${cfg%:*}; k=\${cfg#*:}; d=/mnt/dk1fsx/c-\$c-k-\$k
	mkdir \$d; hammer2 setcomp \$c \$d > /dev/null; hammer2 setcheck \$k \$d > /dev/null
	timeout ${MIN}m $G/src/fsx/fsx -q -p 1000000 -S 0 \$d/fsxfile > $L/fsx-c-\$c-k-\$k.log 2>&1
	echo "c-\$c-k-\$k rc=\$? (124 = tempo scaduto senza errori)" >> $L/esito.txt
done
kill \$B
sleep 20
umount /mnt/dk1fsx; mdconfig -d -u "\${u#md}"
echo FINE >> $L/esito.txt
FINE_CORSA
daemon -o $L/corsa.log /bin/sh $L/corsa.sh
echo "avviato: $L"
