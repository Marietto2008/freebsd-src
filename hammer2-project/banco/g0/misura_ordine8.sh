#!/bin/sh
# misura_ordine8.sh -- DENTRO la VM: cronologia dei buffer da 64 KiB che contengono blocchi INDIRECT da 16 KiB
# passati da setcheck nel thread del sync (classe SYNC), per capire perche' alcuni arrivano sul disco dopo
# l'intestazione anche col kernel #15 (corsa 7). Eventi stampati (tempo in us):
#   H  t hs              intestazione scritta (hs dopo l'incremento)
#   S  t p hs refs       setcheck SYNC di un blocco del buffer p (pend = hs+1)
#   G  t p refs          hammer2_io_getblk che apre un periodo di tenuta (refs == 1 al ritorno) su un buffer osservato
#   R  t p refs          hammer2_io_putblk dell'ultimo riferimento (refs == 1 all'ingresso) su un buffer osservato
#   Rd/Rq/Rb t p         dentro quel putblk: bdwrite / bqrelse / brelse
#   P+ t / P- t          hammer2_io_flush_pinned, inizio e fine;  Pw t p  sua BIO_WRITE
#   F+ t / F- t          vn_fsync_buf del devvp di HAMMER2 nel thread del sync, inizio e fine
#   W  t p hs            bufwrite del buffer p;   TARDI t p hs  la stessa, se un suo blocco e' in ritardo
# Uso: sh misura_ordine8.sh [secondi] [giro-fittizio]   [claude 25/11/2026]
set -u
SEC=${1:-120}
GIRO=${2:-9981}
G=/root/g0
OUT=$G/crash/ordine8-$(date +%Y%m%d-%H%M%S)
kldstat -q -m dtrace || kldload dtraceall
for c in a:vtbd1 b:vtbd2; do
	m="/mnt/h2${c%%:*}"; d="/dev/${c#*:}"
	mount | grep -q " on $m " || mount -t hammer2 "$d@DATA" "$m" || { echo "mount fallito $m"; exit 1; }
done
dtrace -Z -q -b 256m -x switchrate=10hz -x dynvarsize=512m -o "$OUT.dtrace.txt" -n '
self int sp;
self int inpin;
self int fv;
self struct vnode *pinv;
self hammer2_io_t *pdio;
long hs[struct vnode *];
int dev[struct vnode *];
long pend[struct vnode *, long];
int oss[struct vnode *, long];
fbt::hammer2_vfs_sync_pmp:entry { self->sp++; }
fbt::hammer2_vfs_sync_pmp:return /self->sp/ { self->sp--; }

fbt::hammer2_chain_setcheck:entry, fbt::hammer2_chain_modify:entry
{
	this->c = (hammer2_chain_t *)arg0;
	this->ind = this->c->bref.type == 2 && (this->c->bref.data_off & 0x3f) == 14;
	this->v = this->c->hmp->devvp;
	this->b = (long)(this->c->bref.data_off & ~0x3fULL);
	this->p = this->b & ~0xffffLL;
}
fbt::hammer2_chain_setcheck:entry
/this->ind && !(this->c->flags & 0x4) && self->sp/
{
	dev[this->v] = 1;
	pend[this->v, this->b] = pend[this->v, this->b] ? pend[this->v, this->b] : hs[this->v] + 1;
	oss[this->v, this->p] = 1;
	printf("S %d %x %d %x\n", timestamp / 1000, this->p, hs[this->v],
	    this->c->dio ? this->c->dio->refs : 0);
}
fbt::hammer2_chain_modify:entry
/this->ind && pend[this->v, this->b] != 0 && pend[this->v, this->b] > hs[this->v]/
{ pend[this->v, this->b] = 0; }
fbt::_hammer2_chain_delete_helper:entry
{
	this->d = (hammer2_chain_t *)arg1;
	this->dind = this->d->bref.type == 2 && (this->d->bref.data_off & 0x3f) == 14;
	this->dv = this->d->hmp->devvp;
	this->db = (long)(this->d->bref.data_off & ~0x3fULL);
}
fbt::_hammer2_chain_delete_helper:entry
/this->dind && pend[this->dv, this->db] != 0 && pend[this->dv, this->db] > hs[this->dv]/
{ pend[this->dv, this->db] = 0; }

fbt::hammer2_io_getblk:return
/arg1 != 0/
{ this->g = (hammer2_io_t *)arg1; }
fbt::hammer2_io_getblk:return
/arg1 != 0 && oss[this->g->devvp, (long)this->g->pbase] && (this->g->refs & 0xffffff) == 1/
{ printf("G %d %x %x\n", timestamp / 1000, this->g->pbase, this->g->refs); }

fbt::hammer2_io_putblk:entry
{ this->io = *(hammer2_io_t **)arg0; }
fbt::hammer2_io_putblk:entry
/oss[this->io->devvp, (long)this->io->pbase] && (this->io->refs & 0xffffff) == 1/
{ self->pdio = this->io; printf("R %d %x %x\n", timestamp / 1000, this->io->pbase, this->io->refs); }
fbt::bdwrite:entry /self->pdio/ { printf("Rd %d %x\n", timestamp / 1000, self->pdio->pbase); }
fbt::bqrelse:entry /self->pdio/ { printf("Rq %d %x\n", timestamp / 1000, self->pdio->pbase); }
fbt::brelse:entry /self->pdio/ { printf("Rb %d %x\n", timestamp / 1000, self->pdio->pbase); }
fbt::hammer2_io_putblk:return /self->pdio/ { self->pdio = 0; }

fbt::hammer2_io_flush_pinned:entry
{ self->inpin = 1; self->pinv = ((hammer2_dev_t *)arg0)->devvp; printf("P+ %d\n", timestamp / 1000); }
fbt::hammer2_io_flush_pinned:return { self->inpin = 0; printf("P- %d\n", timestamp / 1000); }
fbt::g_io_request:entry
/self->inpin && args[0]->bio_cmd == 0x02/
{
	this->pq = (long)args[0]->bio_offset;
	printf("Pw %d %x\n", timestamp / 1000, this->pq);
}
fbt::vn_fsync_buf:entry /self->sp && dev[(struct vnode *)arg0]/ { self->fv = 1; printf("F+ %d\n", timestamp / 1000); }
fbt::vn_fsync_buf:return /self->fv/ { self->fv = 0; printf("F- %d\n", timestamp / 1000); }

fbt::bufwrite:entry
{ this->h = 0; this->w = args[0]->b_vp; this->q = (long)(args[0]->b_lblkno * 512); }
fbt::bufwrite:entry
/dev[this->w] && args[0]->b_bcount == 65536 && (args[0]->b_lblkno == 0 || args[0]->b_lblkno == 4194304 ||
  args[0]->b_lblkno == 8388608 || args[0]->b_lblkno == 12582912)/
{ this->h = 1; hs[this->w]++; printf("H %d %d\n", timestamp / 1000, hs[this->w]); }
fbt::bufwrite:entry
/dev[this->w] && !this->h && oss[this->w, this->q] && (
  (pend[this->w, this->q] != 0 && hs[this->w] >= pend[this->w, this->q]) ||
  (pend[this->w, this->q + 0x4000] != 0 && hs[this->w] >= pend[this->w, this->q + 0x4000]) ||
  (pend[this->w, this->q + 0x8000] != 0 && hs[this->w] >= pend[this->w, this->q + 0x8000]) ||
  (pend[this->w, this->q + 0xc000] != 0 && hs[this->w] >= pend[this->w, this->q + 0xc000]))/
{ printf("TARDI %d %x %d\n", timestamp / 1000, this->q, hs[this->w]); }
fbt::bufwrite:entry
/dev[this->w] && !this->h && oss[this->w, this->q]/
{
	printf("W %d %x %d\n", timestamp / 1000, this->q, hs[this->w]);
	pend[this->w, this->q] = 0; pend[this->w, this->q + 0x4000] = 0;
	pend[this->w, this->q + 0x8000] = 0; pend[this->w, this->q + 0xc000] = 0;
	oss[this->w, this->q] = 0;
}
fbt::g_io_request:entry
/self->inpin && args[0]->bio_cmd == 0x02/
{
	pend[self->pinv, this->pq] = 0; pend[self->pinv, this->pq + 0x4000] = 0;
	pend[self->pinv, this->pq + 0x8000] = 0; pend[self->pinv, this->pq + 0xc000] = 0;
	oss[self->pinv, this->pq] = 0;
}
tick-1s /++n == '"$SEC"'/ { exit(0); }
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
echo "registro: $OUT.dtrace.txt  righe: $(wc -l < "$OUT.dtrace.txt")  TARDI: $(grep -c '^TARDI ' "$OUT.dtrace.txt")"
