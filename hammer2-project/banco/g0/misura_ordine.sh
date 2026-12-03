#!/bin/sh
# misura_ordine.sh -- DENTRO la VM: ogni blocco a cui il flush calcola il checksum (hammer2_chain_setcheck) per
# l'intestazione N arriva sul disco PRIMA dell'intestazione N?  (ipotesi dei giri 3012/4047)
#   hs[dev]        intestazioni scritte sul dispositivo (bufwrite 64 KiB a 0/2/4/6 GiB sul devvp di HAMMER2)
#   pend[dev,p]    per il buffer da 64 KiB p: hs+1 al primo setcheck non ancora scritto = l'intestazione che deve
#                  precederlo; azzerato dalla prima bufwrite di p sul devvp
#   TARDI          bufwrite di p con hs[dev] >= pend[dev,p]: il blocco e' andato sul disco DOPO l'intestazione
#                  che lo riferisce (un crash in mezzo lascia sul disco il contenuto precedente)
#   PENDENTI       a ogni intestazione: buffer con setcheck non ancora scritti (np[dev])
# Il devvp si riconosce da chain->hmp->devvp al primo setcheck. Previsioni: registri/.../PREVISIONI-ordine.txt
# Carico = crash_carico.sh, senza crash. Uso: sh misura_ordine.sh [secondi] [giro-fittizio]   [claude 25/11/2026]
set -u
SEC=${1:-300}
GIRO=${2:-9989}
G=/root/g0
OUT=$G/crash/ordine-$(date +%Y%m%d-%H%M%S)
kldstat -q -m dtrace || kldload dtraceall
for c in a:vtbd1 b:vtbd2; do
	m="/mnt/h2${c%%:*}"; d="/dev/${c#*:}"
	mount | grep -q " on $m " || mount -t hammer2 "$d@DATA" "$m" || { echo "mount fallito $m"; exit 1; }
done
dtrace -q -x dynvarsize=128m -o "$OUT.dtrace.txt" -n '
long hs[struct vnode *];
long np[struct vnode *];
int dev[struct vnode *];
long pend[struct vnode *, long];
fbt::hammer2_chain_setcheck:entry
{
	this->c = (hammer2_chain_t *)arg0;
	this->v = this->c->hmp->devvp;
	this->p = (long)(this->c->bref.data_off & ~0xffffULL);
	dev[this->v] = 1;
	@n["setcheck"] = count();
}
fbt::hammer2_chain_setcheck:entry
/pend[this->v, this->p] == 0/
{ pend[this->v, this->p] = hs[this->v] + 1; np[this->v]++; }
fbt::bufwrite:entry
{ this->h = 0; }
fbt::bufwrite:entry
/dev[args[0]->b_vp] && args[0]->b_bcount == 65536 && (args[0]->b_lblkno == 0 || args[0]->b_lblkno == 4194304 ||
  args[0]->b_lblkno == 8388608 || args[0]->b_lblkno == 12582912)/
{
	this->h = 1;
	hs[args[0]->b_vp]++;
	@n["intestazioni"] = count();
	@pp["buffer pendenti a ogni intestazione"] = quantize(np[args[0]->b_vp]);
}
fbt::bufwrite:entry
/dev[args[0]->b_vp] && !this->h/
{
	this->w = args[0]->b_vp;
	this->q = (long)(args[0]->b_lblkno * 512);
	@n["scritture di buffer"] = count();
}
fbt::bufwrite:entry
/dev[args[0]->b_vp] && !this->h && args[0]->b_bcount != 65536/
{ @n["scritture di buffer NON da 64 KiB (non controllate)"] = count(); }
fbt::bufwrite:entry
/dev[args[0]->b_vp] && !this->h && pend[this->w, this->q] != 0 && hs[this->w] >= pend[this->w, this->q]/
{
	@n["TARDI: scritto DOPO la sua intestazione"] = count();
	printf("TARDI %d dev %p buf %x intestazione-attesa %d scritte %d\n", timestamp / 1000, this->w, this->q,
	    pend[this->w, this->q], hs[this->w]);
}
fbt::bufwrite:entry
/dev[args[0]->b_vp] && !this->h && pend[this->w, this->q] != 0/
{ pend[this->w, this->q] = 0; np[this->w]--; }
tick-1s /++n == '"$SEC"'/ { exit(0); }
END { printa("%-55s %@d\n", @n); printa(@pp); }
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
grep -v '^TARDI ' "$OUT.dtrace.txt"
echo "righe TARDI: $(grep -c '^TARDI ' "$OUT.dtrace.txt")"
