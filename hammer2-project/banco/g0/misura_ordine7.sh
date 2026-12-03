#!/bin/sh
# misura_ordine7.sh -- (corsa 7: diagnosi senza drop) (corsa 5: + scritture di hammer2_io_flush_pinned e durata del sync) DENTRO la VM: misura dell'ordine blocco -> intestazione, corsa 4 (parere di Opus 25/11).
# Solo INDIRECT da 16 KiB, per blocco. Al setcheck la classe: DESTROY (flags & 0x4, escluso), SYNC (il thread e'
# dentro hammer2_vfs_sync_pmp: pend = hs+1, esatto), ALTRO (contato con la pila, non seguito). Esclusi i blocchi
# superati (chain_modify) o cancellati (delete_helper) prima della loro intestazione.
#   TARDI_SYNC   bufwrite del buffer che contiene b con hs >= pend: b e' andato sul disco dopo la sua intestazione
#   rilascio     pila dell'ultimo rilascio (putblk con refs==1, lettura senza lock: indicativa) di un dio che
#                contiene un blocco gia' in ritardo, e tempo dal suo setcheck
#   fsync        durata di vn_fsync_buf nel thread del sync
# Previsioni: registri/crash-g0-500-k14-20261125/PREVISIONI-ordine4.txt
# Carico = crash_carico.sh, senza crash. Uso: sh misura_ordine4.sh [secondi] [giro-fittizio]   [claude 25/11/2026]
set -u
SEC=${1:-300}
GIRO=${2:-9983}
G=/root/g0
OUT=$G/crash/ordine7-$(date +%Y%m%d-%H%M%S)
kldstat -q -m dtrace || kldload dtraceall
for c in a:vtbd1 b:vtbd2; do
	m="/mnt/h2${c%%:*}"; d="/dev/${c#*:}"
	mount | grep -q " on $m " || mount -t hammer2 "$d@DATA" "$m" || { echo "mount fallito $m"; exit 1; }
done
dtrace -Z -q -x dynvarsize=512m -o "$OUT.dtrace.txt" -n '
self int sp;
self long fs0;
long hs[struct vnode *];
int dev[struct vnode *];
long pend[struct vnode *, long];
long pinned[struct vnode *, long];
long scp[struct vnode *, long];
long lastd[struct vnode *, long];
int lastsc[struct vnode *, long];
self long sp0;
self int inpin;
fbt::hammer2_vfs_sync_pmp:entry { self->sp++; self->sp0 = self->sp == 1 ? timestamp : self->sp0; }
fbt::hammer2_vfs_sync_pmp:return /self->sp == 1/
{ @sy["durata di hammer2_vfs_sync_pmp (us)"] = quantize((timestamp - self->sp0) / 1000); }
fbt::hammer2_vfs_sync_pmp:return /self->sp/ { self->sp--; }
self struct vnode *pinv;
fbt::hammer2_io_flush_pinned:entry
{ self->inpin = 1; self->pinv = ((hammer2_dev_t *)arg0)->devvp; @n["chiamate di flush_pinned"] = count(); }
fbt::hammer2_io_flush_pinned:return { self->inpin = 0; }
fbt::g_io_request:entry
/self->inpin && args[0]->bio_cmd == 0x02/
{
	this->pq = (long)args[0]->bio_offset;
	@n["scritture di flush_pinned (BIO_WRITE)"] = count();
}
fbt::g_io_request:entry
/self->inpin && args[0]->bio_cmd == 0x02 && (
  (pend[self->pinv, this->pq] != 0 && hs[self->pinv] >= pend[self->pinv, this->pq]) ||
  (pend[self->pinv, this->pq + 0x4000] != 0 && hs[self->pinv] >= pend[self->pinv, this->pq + 0x4000]) ||
  (pend[self->pinv, this->pq + 0x8000] != 0 && hs[self->pinv] >= pend[self->pinv, this->pq + 0x8000]) ||
  (pend[self->pinv, this->pq + 0xc000] != 0 && hs[self->pinv] >= pend[self->pinv, this->pq + 0xc000]))/
{ @n["flush_pinned TARDI (non dovrebbe)"] = count(); }
fbt::g_io_request:entry
/self->inpin && args[0]->bio_cmd == 0x02/
{
	pend[self->pinv, this->pq] = 0; pend[self->pinv, this->pq + 0x4000] = 0;
	pend[self->pinv, this->pq + 0x8000] = 0; pend[self->pinv, this->pq + 0xc000] = 0;
}
fbt::vn_fsync_buf:entry /self->sp/ { self->fs0 = timestamp; }
fbt::vn_fsync_buf:return /self->fs0/
{ @fs["vn_fsync_buf nel sync (us)"] = quantize((timestamp - self->fs0) / 1000); self->fs0 = 0; }

fbt::hammer2_chain_setcheck:entry, fbt::hammer2_chain_modify:entry
{
	this->c = (hammer2_chain_t *)arg0;
	this->ind = this->c->bref.type == 2 && (this->c->bref.data_off & 0x3f) == 14;
	this->v = this->c->hmp->devvp;
	this->b = (long)(this->c->bref.data_off & ~0x3fULL);
}
fbt::hammer2_chain_setcheck:entry
/this->ind/
{ dev[this->v] = 1; }
fbt::hammer2_chain_setcheck:entry
/this->ind && (this->c->flags & 0x4)/
{ @n["setcheck DESTROY (esclusi)"] = count(); }
fbt::hammer2_chain_setcheck:entry
/this->ind && !(this->c->flags & 0x4) && !self->sp/
{ @n["setcheck ALTRO (non seguiti)"] = count(); @alt[stack(10)] = count(); }
fbt::hammer2_chain_setcheck:entry
/this->ind && !(this->c->flags & 0x4) && self->sp/
{ @n["setcheck SYNC"] = count(); }
fbt::hammer2_chain_setcheck:entry
/this->ind && !(this->c->flags & 0x4) && self->sp && this->c->dio == NULL/
{ @n["D2 setcheck SYNC con chain->dio NULL"] = count(); }
fbt::hammer2_io_setcheck:entry
{
	this->sd = (hammer2_io_t *)arg0;
	scp[this->sd->devvp, (long)this->sd->pbase] = hs[this->sd->devvp] + 1;
	@n["chiamate di hammer2_io_setcheck"] = count();
}
fbt::hammer2_chain_setcheck:entry
/this->ind && !(this->c->flags & 0x4) && self->sp && pend[this->v, this->b] == 0/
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

fbt::hammer2_io_putblk:entry
{
	this->io = *(hammer2_io_t **)arg0;
	this->iv = this->io->devvp;
	this->ip = (long)this->io->pbase;
	this->last = (this->io->refs & 0xffffff) == 1;
	this->tk = 0;
	this->tk = (pend[this->iv, this->ip] != 0 && hs[this->iv] >= pend[this->iv, this->ip]) ? this->ip :
	    (pend[this->iv, this->ip + 0x4000] != 0 && hs[this->iv] >= pend[this->iv, this->ip + 0x4000]) ?
	    this->ip + 0x4000 :
	    (pend[this->iv, this->ip + 0x8000] != 0 && hs[this->iv] >= pend[this->iv, this->ip + 0x8000]) ?
	    this->ip + 0x8000 :
	    (pend[this->iv, this->ip + 0xc000] != 0 && hs[this->iv] >= pend[this->iv, this->ip + 0xc000]) ?
	    this->ip + 0xc000 : 0;
}
fbt::hammer2_io_putblk:entry
/this->last && dev[this->iv]/
{
	lastd[this->iv, this->ip] = hs[this->iv] + 1;
	lastsc[this->iv, this->ip] = (this->io->refs & 0x04000000) ? 2 : 1;
}
fbt::hammer2_io_putblk:entry
/self->inpin/
{ pinned[this->iv, this->ip] = hs[this->iv] + 1; @n["rilasci di flush_pinned"] = count(); }
fbt::hammer2_io_putblk:entry
/this->last && this->tk/
{
	@n["ultimi rilasci di dio con un blocco in ritardo"] = count();
	@ril[stack(20)] = count();
	@rh["ultimo rilascio tardivo: intestazioni di ritardo"] = quantize(hs[this->iv] - pend[this->iv, this->tk]);
}

fbt::bufwrite:entry
{ this->h = 0; this->w = args[0]->b_vp; this->q = (long)(args[0]->b_lblkno * 512); }
fbt::bufwrite:entry
/dev[this->w] && args[0]->b_bcount == 65536 && (args[0]->b_lblkno == 0 || args[0]->b_lblkno == 4194304 ||
  args[0]->b_lblkno == 8388608 || args[0]->b_lblkno == 12582912)/
{ this->h = 1; hs[this->w]++; @n["intestazioni"] = count(); }
fbt::bufwrite:entry
/dev[this->w] && !this->h && args[0]->b_bcount != 65536/
{ @n["scritture NON da 64 KiB (non controllate)"] = count(); }
fbt::bufwrite:entry
/dev[this->w] && !this->h && (
  (pend[this->w, this->q] != 0 && hs[this->w] >= pend[this->w, this->q]) ||
  (pend[this->w, this->q + 0x4000] != 0 && hs[this->w] >= pend[this->w, this->q + 0x4000]) ||
  (pend[this->w, this->q + 0x8000] != 0 && hs[this->w] >= pend[this->w, this->q + 0x8000]) ||
  (pend[this->w, this->q + 0xc000] != 0 && hs[this->w] >= pend[this->w, this->q + 0xc000]))/
{ @n["buffer con TARDI_SYNC"] = count(); @wst[stack(12)] = count();
  printf("TARDI_SYNC %d buffer %x scritte %d pend %d %d %d %d io_setcheck(hs+1) %d ultimo_rilascio(hs+1) %d sc %d\n",
  timestamp / 1000, this->q, hs[this->w], pend[this->w, this->q], pend[this->w, this->q + 0x4000],
  pend[this->w, this->q + 0x8000], pend[this->w, this->q + 0xc000], scp[this->w, this->q], lastd[this->w, this->q],
  lastsc[this->w, this->q]); printf("        pinned(hs+1) %d %d %d %d\n", pinned[this->w, this->q], pinned[this->w, this->q + 0x4000], pinned[this->w, this->q + 0x8000], pinned[this->w, this->q + 0xc000]); }
fbt::bufwrite:entry
/dev[this->w] && !this->h/
{
	pend[this->w, this->q] = 0; pend[this->w, this->q + 0x4000] = 0;
	pend[this->w, this->q + 0x8000] = 0; pend[this->w, this->q + 0xc000] = 0;
}
tick-1s /++n == '"$SEC"'/ { exit(0); }
END {
	printa("%-55s %@d\n", @n);
	printa(@fs); printa(@sy); printa(@rh);
	printf("\n== pile dei setcheck ALTRO (prime 6)\n"); trunc(@alt, 6); printa(@alt);
	printf("\n== pile delle bufwrite TARDI_SYNC (prime 6)\n"); trunc(@wst, 6); printa(@wst);
	printf("\n== pile degli ultimi rilasci tardivi (prime 8)\n"); trunc(@ril, 8); printa(@ril);
}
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
grep -v '^TARDI_SYNC ' "$OUT.dtrace.txt"
echo "righe TARDI_SYNC: $(grep -c '^TARDI_SYNC ' "$OUT.dtrace.txt")"
