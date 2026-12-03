#!/bin/sh
# sequenza_foglia.sh -- DENTRO la VM: sequenza temporale, per la foglia 0 della freemap di vtbd1, di modifiche
# (puntatore catena, flags, fmepoch catena/dispositivo, blocco), flush della foglia, flush di fchain.  [claude 24/11]
set -u
G=/root/g0
kldstat -q -m dtrace || kldload dtraceall
for c in a:vtbd1 b:vtbd2; do
	m="/mnt/h2${c%%:*}"; d="/dev/${c#*:}"
	mount | grep -q " on $m " || mount -t hammer2 "$d@DATA" "$m" || { echo "mount fallito $m"; exit 1; }
done
sh "$G/crash_carico.sh" 9994 > /dev/null 2>&1 &
CARICO=$!
dtrace -q -o $G/crash/sequenza-foglia.txt -n '
fbt::hammer2_chain_modify:entry /((hammer2_chain_t *)arg0)->bref.type == 6 && ((hammer2_chain_t *)arg0)->bref.key == 0 &&
  (((hammer2_chain_t *)arg0)->flags & 1) == 0/
{ this->c = (hammer2_chain_t *)arg0;
  printf("%d MODIFICA dev=%p catena=%p flags=%x ep_catena=%d ep_dev=%d blocco=%d\n", timestamp/1000000, this->c->hmp->devvp,
    this->c, this->c->flags, this->c->fmepoch, this->c->hmp->fmepoch, (this->c->bref.data_off >> 16) & 0x3f); }
fbt::hammer2_flush_core:entry /((hammer2_chain_t *)arg1)->bref.type == 6 && ((hammer2_chain_t *)arg1)->bref.key == 0/
{ this->c = (hammer2_chain_t *)arg1;
  printf("%d FLUSH-FOGLIA dev=%p catena=%p blocco=%d\n", timestamp/1000000, this->c->hmp->devvp, this->c, (this->c->bref.data_off >> 16) & 0x3f); }
fbt::hammer2_flush:entry /(hammer2_chain_t *)arg0 == &((hammer2_chain_t *)arg0)->hmp->fchain/
{ printf("%d FLUSH-FCHAIN dev=%p ep_dev=%d\n", timestamp/1000000, ((hammer2_chain_t *)arg0)->hmp->devvp, ((hammer2_chain_t *)arg0)->hmp->fmepoch); }
tick-20s { exit(0); }'
kill $CARICO 2>/dev/null
pkill -f '^/root/g0/src/fsx/fsx -q -S 0' ; pkill -f '^/bin/sh -c while :; do cp -R' ; pkill -f '^/bin/sh -c while :; do hammer2 bulkfree'
pkill -x fsx; sleep 3
echo fatto
