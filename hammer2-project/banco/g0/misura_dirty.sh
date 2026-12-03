#!/bin/sh
# misura_dirty.sh -- DENTRO la VM: il bit HAMMER2_DIO_DIRTY si perde? (ipotesi del giro 3012)
#   sd[dio] = 1 al ritorno di hammer2_io_setdirty (il bit e' acceso); a ogni hammer2_io_putblk:entry, se sd[dio]
#   e DIRTY (0x10000000) manca in dio->refs, il bit e' stato cancellato da un RMW concorrente -> PERSO.
#   sd si azzera all'ultimo rilascio (refs & 0xFFFFFF == 1), dove DIRTY viene consumato di proposito.
# Previsioni: registri/crash-g0-500-k13-20261125/PREVISIONI-dirty.txt
# Carico = crash_carico.sh, senza crash. Uso: sh misura_dirty.sh [secondi] [giro-fittizio]   [claude 25/11/2026]
set -u
SEC=${1:-600}
GIRO=${2:-9998}
G=/root/g0
OUT=$G/crash/dirty-$(date +%Y%m%d-%H%M%S)
kldstat -q -m dtrace || kldload dtraceall
for c in a:vtbd1 b:vtbd2; do
	m="/mnt/h2${c%%:*}"; d="/dev/${c#*:}"
	mount | grep -q " on $m " || mount -t hammer2 "$d@DATA" "$m" || { echo "mount fallito $m"; exit 1; }
done
dtrace -q -x dynvarsize=64m -o "$OUT.dtrace.txt" -n '
self hammer2_io_t *sdio;
int sd[hammer2_io_t *];
fbt::hammer2_io_setdirty:entry
{ self->sdio = (hammer2_io_t *)arg0; @n["D2 setdirty"] = count(); }
fbt::hammer2_io_setdirty:return
/self->sdio/
{ sd[self->sdio] = 1; self->sdio = 0; }
fbt::hammer2_io_putblk:entry
{
	this->dio = *(hammer2_io_t **)arg0;
	this->refs = this->dio->refs;
	@n["D2 putblk"] = count();
}
fbt::hammer2_io_putblk:entry
/sd[this->dio] && (this->refs & 0x10000000) == 0/
{
	@n["D1 PERSO (setdirty fatto, DIRTY assente)"] = count();
	printf("PERSO %d dio %p pbase %x refs %x\n", timestamp / 1000, this->dio, this->dio->pbase, this->refs);
}
fbt::hammer2_io_putblk:entry
/(this->refs & 0xFFFFFF) == 1 && (this->refs & 0x10000000)/
{ @n["D2 ultimi rilasci con DIRTY"] = count(); }
fbt::hammer2_io_putblk:entry
/(this->refs & 0xFFFFFF) == 1/
{ sd[this->dio] = 0; }
tick-1s /++n == '"$SEC"'/ { exit(0); }
END { printa("%-50s %@d\n", @n); }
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
grep -v '^PERSO ' "$OUT.dtrace.txt"
echo "righe PERSO: $(grep -c '^PERSO ' "$OUT.dtrace.txt")"
