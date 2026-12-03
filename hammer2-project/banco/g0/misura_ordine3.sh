#!/bin/sh
# misura_ordine3.sh -- (corsa 3: anche le cancellazioni, e le scritture disallineate) DENTRO la VM: un blocco INDIRETTO da 16 KiB riferito dall'intestazione N arriva sul disco
# DOPO N?  Corsa 2 della misura dell'ordine (la corsa 1 contava anche i blocchi superati).
#   pend[dev,b]   blocco b (data_off & ~0x3f) di un indiretto da 16 KiB: hs+1 al setcheck (l'intestazione che
#                 deve seguirlo)
#   superato      la catena entra in hammer2_chain_modify mentre pend[dev,b] > hs (la sua intestazione non e' ancora
#                 scritta): l'intestazione riferira' la copia nuova, b non deve andare sul disco -> pend = 0
#   TARDI3        bufwrite del buffer da 64 KiB che contiene b con hs >= pend[dev,b]: b e' andato sul disco dopo
#                 un'intestazione che lo riferiva
# Previsioni: registri/crash-g0-500-k14-20261125/PREVISIONI-ordine.txt (corsa 2).
# Carico = crash_carico.sh, senza crash. Uso: sh misura_ordine2.sh [secondi] [giro-fittizio]   [claude 25/11/2026]
set -u
SEC=${1:-300}
GIRO=${2:-9987}
G=/root/g0
OUT=$G/crash/ordine3-$(date +%Y%m%d-%H%M%S)
kldstat -q -m dtrace || kldload dtraceall
for c in a:vtbd1 b:vtbd2; do
	m="/mnt/h2${c%%:*}"; d="/dev/${c#*:}"
	mount | grep -q " on $m " || mount -t hammer2 "$d@DATA" "$m" || { echo "mount fallito $m"; exit 1; }
done
dtrace -q -x dynvarsize=128m -o "$OUT.dtrace.txt" -n '
long hs[struct vnode *];
int dev[struct vnode *];
long pend[struct vnode *, long];
fbt::hammer2_chain_setcheck:entry, fbt::hammer2_chain_modify:entry
{
	this->c = (hammer2_chain_t *)arg0;
	this->ind = this->c->bref.type == 2 && (this->c->bref.data_off & 0x3f) == 14;
	this->v = this->c->hmp->devvp;
	this->b = (long)(this->c->bref.data_off & ~0x3fULL);
}
fbt::hammer2_chain_setcheck:entry
/this->ind/
{ dev[this->v] = 1; @n["setcheck di indiretti 16K"] = count(); }
fbt::hammer2_chain_setcheck:entry
/this->ind && pend[this->v, this->b] == 0/
{ pend[this->v, this->b] = hs[this->v] + 1; }
fbt::hammer2_chain_modify:entry
/this->ind && pend[this->v, this->b] != 0 && pend[this->v, this->b] > hs[this->v]/
{ pend[this->v, this->b] = 0; @n["superati prima della loro intestazione"] = count(); }
fbt::_hammer2_chain_delete_helper:entry
{
	this->d = (hammer2_chain_t *)arg1;
	this->dind = this->d->bref.type == 2 && (this->d->bref.data_off & 0x3f) == 14;
	this->dv = this->d->hmp->devvp;
	this->db = (long)(this->d->bref.data_off & ~0x3fULL);
}
fbt::_hammer2_chain_delete_helper:entry
/this->dind && pend[this->dv, this->db] != 0 && pend[this->dv, this->db] > hs[this->dv]/
{ pend[this->dv, this->db] = 0; @n["cancellati prima della loro intestazione"] = count(); }
fbt::bufwrite:entry
{ this->h = 0; this->w = args[0]->b_vp; this->q = (long)(args[0]->b_lblkno * 512); }
fbt::bufwrite:entry
/dev[this->w] && (this->q & 0xffff) != 0/
{ @n["bufwrite DISALLINEATE (offset non multiplo di 64K)"] = count(); @st[args[0]->b_bcount, stack(16)] = count(); }
fbt::bufwrite:entry
/dev[this->w] && args[0]->b_bcount == 65536 && (args[0]->b_lblkno == 0 || args[0]->b_lblkno == 4194304 ||
  args[0]->b_lblkno == 8388608 || args[0]->b_lblkno == 12582912)/
{ this->h = 1; hs[this->w]++; @n["intestazioni"] = count(); }
fbt::bufwrite:entry
/dev[this->w] && !this->h && args[0]->b_bcount != 65536/
{ @n["scritture NON da 64 KiB (non controllate)"] = count(); }
fbt::bufwrite:entry
/dev[this->w] && !this->h && pend[this->w, this->q] != 0 && hs[this->w] >= pend[this->w, this->q]/
{ @n["TARDI3"] = count(); printf("TARDI3 %d blocco %x atteso-prima-di %d scritte %d\n", timestamp / 1000,
  this->q, pend[this->w, this->q], hs[this->w]); }
fbt::bufwrite:entry
/dev[this->w] && !this->h && pend[this->w, this->q + 0x4000] != 0 && hs[this->w] >= pend[this->w, this->q + 0x4000]/
{ @n["TARDI3"] = count(); printf("TARDI3 %d blocco %x atteso-prima-di %d scritte %d\n", timestamp / 1000,
  this->q + 0x4000, pend[this->w, this->q + 0x4000], hs[this->w]); }
fbt::bufwrite:entry
/dev[this->w] && !this->h && pend[this->w, this->q + 0x8000] != 0 && hs[this->w] >= pend[this->w, this->q + 0x8000]/
{ @n["TARDI3"] = count(); printf("TARDI3 %d blocco %x atteso-prima-di %d scritte %d\n", timestamp / 1000,
  this->q + 0x8000, pend[this->w, this->q + 0x8000], hs[this->w]); }
fbt::bufwrite:entry
/dev[this->w] && !this->h && pend[this->w, this->q + 0xc000] != 0 && hs[this->w] >= pend[this->w, this->q + 0xc000]/
{ @n["TARDI3"] = count(); printf("TARDI3 %d blocco %x atteso-prima-di %d scritte %d\n", timestamp / 1000,
  this->q + 0xc000, pend[this->w, this->q + 0xc000], hs[this->w]); }
fbt::bufwrite:entry
/dev[this->w] && !this->h/
{
	pend[this->w, this->q] = 0; pend[this->w, this->q + 0x4000] = 0;
	pend[this->w, this->q + 0x8000] = 0; pend[this->w, this->q + 0xc000] = 0;
}
tick-1s /++n == '"$SEC"'/ { exit(0); }
END { printa("%-55s %@d\n", @n); trunc(@st, 6); printa(@st); }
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
grep -v '^TARDI3 ' "$OUT.dtrace.txt"
echo "righe TARDI3: $(grep -c '^TARDI3 ' "$OUT.dtrace.txt")"
grep '^TARDI3 ' "$OUT.dtrace.txt" | head -5
