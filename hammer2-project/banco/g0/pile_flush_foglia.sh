#!/bin/sh
# pile_flush_foglia.sh -- DENTRO la VM: chi fa il flush (hammer2_flush_core) delle foglie della freemap, sotto
# il carico del ciclo dei crash. Uscita: pile aggregate in /root/g0/crash/pile-flush-foglia.txt  [claude 24/11/2026]
set -u
G=/root/g0
kldstat -q -m dtrace || kldload dtraceall
for c in a:vtbd1 b:vtbd2; do
	m="/mnt/h2${c%%:*}"; d="/dev/${c#*:}"
	mount | grep -q " on $m " || mount -t hammer2 "$d@DATA" "$m" || { echo "mount fallito $m"; exit 1; }
done
sh "$G/crash_carico.sh" 9998 > /dev/null 2>&1 &
CARICO=$!
dtrace -q -o $G/crash/pile-flush-foglia.txt -n '
fbt::hammer2_flush_core:entry /((hammer2_chain_t *)arg1)->bref.type == 6/ { @pile[stack(14)] = count(); }
fbt::hammer2_flush:entry /((hammer2_chain_t *)arg0) == &((hammer2_chain_t *)arg0)->hmp->fchain/ { @fchain = count(); }
tick-40s { exit(0); }'
kill $CARICO 2>/dev/null
pkill -f '^/root/g0/src/fsx/fsx -q -S 0' ; pkill -f '^/bin/sh -c while :; do cp -R' ; pkill -f '^/bin/sh -c while :; do hammer2 bulkfree'
pkill -x fsx; sleep 3
umount /mnt/h2a || { sleep 5; umount /mnt/h2a; }
umount /mnt/h2b
echo fatto
