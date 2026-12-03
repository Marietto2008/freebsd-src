#!/bin/sh
# misura_freemap.sh -- DENTRO la VM: misure P1/P2 del parere di Opus (24/11/2026) sulla rotazione della freemap.
# Eventi, uno per riga, per TUTTI i blocchi della freemap (bref.type 5 nodo, 6 foglia):
#   R  prenotazione di una copia nuova   (hammer2_freemap_alloc entry/return; data_off nuovo al ritorno)
#   W  scrittura del blocco nel flush    (hammer2_chain_setcheck: punto esatto della scrittura, flush.c:731)
#   F  inizio di un flush di fchain      (hammer2_flush su &hmp->fchain)
#   H  scrittura di un'intestazione      (bufwrite 64 KiB a 0/2/4/6 GiB; il dispositivo si filtra dopo)
# Identita' del blocco = devvp, tipo, key, keybits (NON il puntatore della catena, che cambia).
# Carico = crash_carico.sh, senza crash. Analisi sull'host: analisi_p1p2.py.
# Uso: sh misura_freemap.sh [secondi] [giro-fittizio]   [claude 24/11/2026]
set -u
SEC=${1:-120}
GIRO=${2:-9990}
G=/root/g0
OUT=$G/crash/p1p2-$(date +%Y%m%d-%H%M%S).txt
kldstat -q -m dtrace || kldload dtraceall
for c in a:vtbd1 b:vtbd2; do
	m="/mnt/h2${c%%:*}"; d="/dev/${c#*:}"
	mount | grep -q " on $m " || mount -t hammer2 "$d@DATA" "$m" || { echo "mount fallito $m"; exit 1; }
done
dtrace -q -b 64m -o "$OUT" -n '
fbt::hammer2_freemap_alloc:entry
/((hammer2_chain_t *)arg0)->bref.type == 5 || ((hammer2_chain_t *)arg0)->bref.type == 6/
{ self->c = (hammer2_chain_t *)arg0; }
fbt::hammer2_freemap_alloc:return
/self->c/
{ printf("%d R %p %d %x %d %x\n", timestamp / 1000, self->c->hmp->devvp, self->c->bref.type, self->c->bref.key,
    self->c->bref.keybits, self->c->bref.data_off); self->c = 0; }
fbt::hammer2_chain_setcheck:entry
/((hammer2_chain_t *)arg0)->bref.type == 5 || ((hammer2_chain_t *)arg0)->bref.type == 6/
{ this->c = (hammer2_chain_t *)arg0;
  printf("%d W %p %d %x %d %x\n", timestamp / 1000, this->c->hmp->devvp, this->c->bref.type, this->c->bref.key,
    this->c->bref.keybits, this->c->bref.data_off); }
fbt::hammer2_flush:entry
/(hammer2_chain_t *)arg0 == &((hammer2_chain_t *)arg0)->hmp->fchain/
{ printf("%d F %p\n", timestamp / 1000, ((hammer2_chain_t *)arg0)->hmp->devvp); }
fbt::bufwrite:entry
/args[0]->b_bcount == 65536 && (args[0]->b_lblkno == 0 || args[0]->b_lblkno == 4194304 ||
  args[0]->b_lblkno == 8388608 || args[0]->b_lblkno == 12582912)/
{ printf("%d H %p %d\n", timestamp / 1000, args[0]->b_vp, args[0]->b_lblkno / 4194304); }
tick-1s /++n == '"$SEC"'/ { exit(0); }
' &
DT=$!
sleep 3
sh "$G/crash_carico.sh" "$GIRO" > /dev/null 2>&1 &
CARICO=$!
wait $DT
kill $CARICO 2>/dev/null
pkill -f '^/root/g0/src/fsx/fsx -q -S 0' ; pkill -f '^/bin/sh -c while :; do cp -R' ; pkill -f '^/bin/sh -c while :; do hammer2 bulkfree'
pkill -x fsx; sleep 3
echo "registro: $OUT  righe: $(wc -l < "$OUT")"
