#!/bin/sh
# fchain_per_intestazione.sh -- DENTRO la VM: quanti flush di fchain (hammer2_flush su &hmp->fchain) avvengono fra
# due scritture d'intestazione dello stesso dispositivo, e da dove sono chiamati.  [claude 24/11/2026]
set -u
G=/root/g0
kldstat -q -m dtrace || kldload dtraceall
for c in a:vtbd1 b:vtbd2; do
	m="/mnt/h2${c%%:*}"; d="/dev/${c#*:}"
	mount | grep -q " on $m " || mount -t hammer2 "$d@DATA" "$m" || { echo "mount fallito $m"; exit 1; }
done
sh "$G/crash_carico.sh" 9996 > /dev/null 2>&1 &
CARICO=$!
dtrace -q -o $G/crash/fchain-per-intestazione.txt -n '
fbt::hammer2_flush:entry /(hammer2_chain_t *)arg0 == &((hammer2_chain_t *)arg0)->hmp->fchain/
{ n[((hammer2_chain_t *)arg0)->hmp->devvp]++; @chi[stack(5)] = count(); }
fbt::bufwrite:entry /args[0]->b_bcount == 65536 && (args[0]->b_lblkno == 0 || args[0]->b_lblkno == 4194304 ||
  args[0]->b_lblkno == 8388608 || args[0]->b_lblkno == 12582912) && n[args[0]->b_vp] != 0/
{ @flush_di_fchain_per_intestazione[n[args[0]->b_vp]] = count(); n[args[0]->b_vp] = 0; }
tick-40s { exit(0); }'
kill $CARICO 2>/dev/null
pkill -f '^/root/g0/src/fsx/fsx -q -S 0' ; pkill -f '^/bin/sh -c while :; do cp -R' ; pkill -f '^/bin/sh -c while :; do hammer2 bulkfree'
pkill -x fsx; sleep 3
cat $G/crash/fchain-per-intestazione.txt
