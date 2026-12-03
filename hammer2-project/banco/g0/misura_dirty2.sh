#!/bin/sh
# misura_dirty2.sh -- DENTRO la VM: scritture perse per un DIRTY cancellato (ipotesi del giro 3012), definizione
# esatta. sd[dio] = 1 al ritorno di hammer2_io_setdirty. Dentro hammer2_io_putblk (self->dio dall'ingresso al
# ritorno) il rilascio finale chiama bdwrite/bawrite/cluster_write se DIRTY c'e' (sd = 0), bqrelse/brelse se
# no: bqrelse/brelse con sd[dio] = 1 = buffer modificato rilasciato PULITO = scrittura persa.
# Previsioni: registri/crash-g0-500-k13-20261125/PREVISIONI-dirty.txt (corsa 2).
# Carico = crash_carico.sh, senza crash. Uso: sh misura_dirty2.sh [secondi] [giro-fittizio]   [claude 25/11/2026]
set -u
SEC=${1:-300}
GIRO=${2:-9999}
G=/root/g0
OUT=$G/crash/dirty2-$(date +%Y%m%d-%H%M%S)
kldstat -q -m dtrace || kldload dtraceall
for c in a:vtbd1 b:vtbd2; do
	m="/mnt/h2${c%%:*}"; d="/dev/${c#*:}"
	mount | grep -q " on $m " || mount -t hammer2 "$d@DATA" "$m" || { echo "mount fallito $m"; exit 1; }
done
dtrace -Z -q -x dynvarsize=64m -o "$OUT.dtrace.txt" -n '
self hammer2_io_t *sdio;
self hammer2_io_t *pdio;
int sd[hammer2_io_t *];
fbt::hammer2_io_setdirty:entry
{ self->sdio = (hammer2_io_t *)arg0; @n["setdirty"] = count(); }
fbt::hammer2_io_setdirty:return
/self->sdio/
{ sd[self->sdio] = 1; self->sdio = 0; }
fbt::hammer2_io_putblk:entry
{ self->pdio = *(hammer2_io_t **)arg0; }
fbt::bdwrite:entry, fbt::bawrite:entry, fbt::cluster_write:entry
/self->pdio/
{ sd[self->pdio] = 0; @n["rilascio finale SCRITTO (bdwrite/bawrite/cluster)"] = count(); }
fbt::bqrelse:entry, fbt::brelse:entry
/self->pdio && sd[self->pdio]/
{
	@n["E1 rilascio finale PULITO dopo setdirty (scrittura persa)"] = count();
	printf("PERSA %d dio %p pbase %x %s\n", timestamp / 1000, self->pdio, self->pdio->pbase, probefunc);
	sd[self->pdio] = 0;
}
fbt::bqrelse:entry, fbt::brelse:entry
/self->pdio/
{ @n["rilascio finale pulito (totale)"] = count(); }
fbt::hammer2_io_putblk:return
/self->pdio/
{ self->pdio = 0; }
tick-1s /++n == '"$SEC"'/ { exit(0); }
END { printa("%-58s %@d\n", @n); }
' &
DT=$!
sleep 3
sh "$G/crash_carico.sh" "$GIRO" > "$OUT.marcatori-grezzi.txt" 2>&1 &
CARICO=$!
wait $DT
kill $CARICO 2>/dev/null
pkill -f '^/root/g0/src/fsx/fsx -q -S 0' ; pkill -f '^/bin/sh -c while :; do cp -R' ; pkill -f '^/bin/sh -c while :; do hammer2 bulkfree'
pkill -x fsx; sleep 3
for m in /mnt/h2a /mnt/h2b; do umount "$m" || echo "SMONTAGGIO FALLITO $m"; done
echo "registro: $OUT.dtrace.txt"
grep -v '^PERSA ' "$OUT.dtrace.txt"
echo "righe PERSA: $(grep -c '^PERSA ' "$OUT.dtrace.txt")"
