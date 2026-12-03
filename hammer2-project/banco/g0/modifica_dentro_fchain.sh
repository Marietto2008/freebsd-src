#!/bin/sh
# modifica_dentro_fchain.sh -- DENTRO la VM: pile delle modifiche della foglia 0 della freemap avvenute DENTRO un
# hammer2_flush(fchain), cioe' dal thread stesso del flush.  [claude 24/11/2026]
set -u
G=/root/g0
kldstat -q -m dtrace || kldload dtraceall
for c in a:vtbd1 b:vtbd2; do
	m="/mnt/h2${c%%:*}"; d="/dev/${c#*:}"
	mount | grep -q " on $m " || mount -t hammer2 "$d@DATA" "$m" || { echo "mount fallito $m"; exit 1; }
done
sh "$G/crash_carico.sh" 9993 > /dev/null 2>&1 &
CARICO=$!
dtrace -q -o $G/crash/modifica-dentro-fchain.txt -n '
fbt::hammer2_flush:entry /(hammer2_chain_t *)arg0 == &((hammer2_chain_t *)arg0)->hmp->fchain/ { self->inf = 1; }
fbt::hammer2_flush:return /self->inf/ { self->inf = 0; }
fbt::hammer2_chain_modify:entry /self->inf && ((hammer2_chain_t *)arg0)->bref.type == 6 &&
  (((hammer2_chain_t *)arg0)->flags & 1) == 0/ { @[stack(16)] = count(); }
tick-20s { exit(0); }'
kill $CARICO 2>/dev/null
pkill -f '^/root/g0/src/fsx/fsx -q -S 0' ; pkill -f '^/bin/sh -c while :; do cp -R' ; pkill -f '^/bin/sh -c while :; do hammer2 bulkfree'
pkill -x fsx; sleep 3
cat $G/crash/modifica-dentro-fchain.txt
