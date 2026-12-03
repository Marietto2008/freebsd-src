#!/bin/sh
# chi_modifica_foglia.sh -- DENTRO la VM: pile delle prenotazioni di una copia nuova per la foglia 0 della
# freemap (hammer2_freemap_alloc su bref.type 6, key 0), e quante volte il caso FREEMAP (flush_core su fchain)
# viene eseguito per ogni hammer2_flush(fchain).  [claude 24/11/2026]
set -u
G=/root/g0
kldstat -q -m dtrace || kldload dtraceall
for c in a:vtbd1 b:vtbd2; do
	m="/mnt/h2${c%%:*}"; d="/dev/${c#*:}"
	mount | grep -q " on $m " || mount -t hammer2 "$d@DATA" "$m" || { echo "mount fallito $m"; exit 1; }
done
sh "$G/crash_carico.sh" 9995 > /dev/null 2>&1 &
CARICO=$!
dtrace -q -o $G/crash/chi-modifica-foglia.txt -n '
fbt::hammer2_freemap_alloc:entry /((hammer2_chain_t *)arg0)->bref.type == 6 && ((hammer2_chain_t *)arg0)->bref.key == 0/
{ @chi[stack(9)] = count(); }
fbt::hammer2_flush:entry /(hammer2_chain_t *)arg0 == &((hammer2_chain_t *)arg0)->hmp->fchain/ { self->inf = 1; self->passi = 0; }
fbt::hammer2_flush_core:entry /self->inf && (hammer2_chain_t *)arg1 == &((hammer2_chain_t *)arg1)->hmp->fchain/ { self->passi++; }
fbt::hammer2_flush:return /self->inf/ { @passi_fchain_per_flush[self->passi] = count(); self->inf = 0; }
tick-40s { exit(0); }'
kill $CARICO 2>/dev/null
pkill -f '^/root/g0/src/fsx/fsx -q -S 0' ; pkill -f '^/bin/sh -c while :; do cp -R' ; pkill -f '^/bin/sh -c while :; do hammer2 bulkfree'
pkill -x fsx; sleep 3
cat $G/crash/chi-modifica-foglia.txt
