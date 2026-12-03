#!/bin/sh
# rotazione_freemap.sh -- DENTRO la VM: misura quante copie (0-7) avanza la foglia 0 della freemap per ogni
# intestazione del volume scritta, sotto lo stesso carico del ciclo dei crash (crash_carico.sh), SENZA crash.
# Difetto del giro 422 (24/11): fra due intestazioni la foglia e' avanzata di 3 copie e ha sovrascritto quella
# della riserva piu' vecchia. Il progetto (8 copie, 4 intestazioni) regge solo fino a 2 per intestazione.
# Uso: sh rotazione_freemap.sh [secondi]   -> /root/g0/crash/rotazione-<data>.txt   [claude 24/11/2026]
set -u
SEC=${1:-120}
G=/root/g0
OUT=$G/crash/rotazione-$(date +%Y%m%d-%H%M%S).txt
kldstat -q -m dtrace || kldload dtraceall
for c in a:vtbd1 b:vtbd2; do
	m="/mnt/h2${c%%:*}"; d="/dev/${c#*:}"
	mount | grep -q " on $m " || mount -t hammer2 "$d@DATA" "$m" || { echo "mount fallito $m"; exit 1; }
done
# blocchi in unita' di DEV_BSIZE: intestazioni a 0, 2, 4, 6 GB; zona riservata della zona 0 = primi 4 MB
dtrace -q -o "$OUT" -n '
fbt::hammer2_freemap_alloc:entry
/((hammer2_chain_t *)arg0)->bref.type == 6 && ((hammer2_chain_t *)arg0)->bref.key == 0/
{ self->c = (hammer2_chain_t *)arg0; self->vecchio = self->c->bref.data_off; }
fbt::hammer2_freemap_alloc:return
/self->c/
{ printf("%d PRENOTA dev=%p foglia blocco %d -> %d\n", timestamp / 1000000, self->c->hmp->devvp,
    (self->vecchio >> 16) & 0x3f, (self->c->bref.data_off >> 16) & 0x3f); self->c = 0; }
fbt::bufwrite:entry
/args[0]->b_bcount == 65536 && (args[0]->b_lblkno == 0 || args[0]->b_lblkno == 4194304 ||
  args[0]->b_lblkno == 8388608 || args[0]->b_lblkno == 12582912)/
{ printf("%d INTESTAZIONE dev=%p zona %d\n", timestamp / 1000000, args[0]->b_vp, args[0]->b_lblkno / 4194304); }
fbt::bufwrite:entry
/args[0]->b_lblkno > 0 && args[0]->b_lblkno < 8192/
{ printf("%d SCRIVE dev=%p blocco %d byte %d\n", timestamp / 1000000, args[0]->b_vp, args[0]->b_lblkno / 128,
    args[0]->b_bcount); }
tick-1s /++n == '"$SEC"'/ { exit(0); }
' &
DT=$!
sleep 3
# il carico vero, uscita marcatori buttata; tutto in un gruppo di processi da fermare alla fine
sh "$G/crash_carico.sh" 9999 > /dev/null 2>&1 &
CARICO=$!
wait $DT
kill $CARICO 2>/dev/null
pkill -f '^/root/g0/src/fsx/fsx -q -S 0' ; pkill -f '^/bin/sh -c while :; do cp -R' ; pkill -f '^/bin/sh -c while :; do hammer2 bulkfree'
pkill -x fsx; sleep 2
umount /mnt/h2a; umount /mnt/h2b
echo "registro: $OUT"
echo "prenotazioni: $(grep -c PRENOTA "$OUT")  intestazioni: $(grep -c INTESTAZIONE "$OUT")  scritture zona riservata: $(grep -c SCRIVE "$OUT")"
