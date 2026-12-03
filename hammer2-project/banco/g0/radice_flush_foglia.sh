#!/bin/sh
# radice_flush_foglia.sh -- DENTRO la VM: per ogni flush di una foglia della freemap (hammer2_flush_core su
# bref.type 6), quale catena e' la RADICE del hammer2_flush in corso: fchain, vchain o altro.  [claude 24/11/2026]
set -u
G=/root/g0
kldstat -q -m dtrace || kldload dtraceall
for c in a:vtbd1 b:vtbd2; do
	m="/mnt/h2${c%%:*}"; d="/dev/${c#*:}"
	mount | grep -q " on $m " || mount -t hammer2 "$d@DATA" "$m" || { echo "mount fallito $m"; exit 1; }
done
sh "$G/crash_carico.sh" 9997 > /dev/null 2>&1 &
CARICO=$!
dtrace -q -o $G/crash/radice-flush-foglia.txt -n '
fbt::hammer2_flush:entry { self->radice = (hammer2_chain_t *)arg0; }
fbt::hammer2_flush:return { self->radice = 0; }
fbt::hammer2_flush_core:entry /self->radice && ((hammer2_chain_t *)arg1)->bref.type == 6/
{
	@[self->radice == &self->radice->hmp->fchain ? "radice fchain" :
	  self->radice == &self->radice->hmp->vchain ? "radice vchain" : "radice ALTRA"] = count();
}
fbt::hammer2_flush_core:entry /!self->radice && ((hammer2_chain_t *)arg1)->bref.type == 6/ { @["fuori da hammer2_flush"] = count(); }
tick-40s { exit(0); }'
kill $CARICO 2>/dev/null
pkill -f '^/root/g0/src/fsx/fsx -q -S 0' ; pkill -f '^/bin/sh -c while :; do cp -R' ; pkill -f '^/bin/sh -c while :; do hammer2 bulkfree'
pkill -x fsx; sleep 3
cat $G/crash/radice-flush-foglia.txt
