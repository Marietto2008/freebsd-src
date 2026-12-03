#!/bin/sh
# misura_ordine9.sh -- DENTRO la VM: un blocco INDIRECT da 16 KiB riferito dall'intestazione del SUO sync arriva
# sul disco dopo quell'intestazione?  Attribuzione esatta per sync (le corse 2-8 assumevano sync non sovrapposti:
# corsa 8, due hammer2_vfs_sync_pmp si sovrappongono e i blocchi del secondo finivano attribuiti al primo).
#   seq       numero di ogni hammer2_vfs_sync_pmp di primo livello (self->seq nel suo thread)
#   pseq[b]   sync che ha fatto il setcheck del blocco b (classe SYNC = thread con seq, non DESTROY)
#   hdr[s]    numero dell'intestazione scritta dal thread del sync s (0 = non ancora)
#   TARDI9    bufwrite del buffer di b quando hdr[pseq[b]] != 0: b e' sul disco dopo l'intestazione del suo sync
#   superati / cancellati prima dell'intestazione del loro sync: tolti
# Previsioni: registri/crash-g0-500-k14-20261125/PREVISIONI-ordine6.txt (corsa 9).
# Carico = crash_carico.sh, senza crash. Uso: sh misura_ordine9.sh [secondi] [giro-fittizio]   [claude 25/11/2026]
set -u
SEC=${1:-300}
GIRO=${2:-9980}
G=/root/g0
OUT=$G/crash/ordine9-$(date +%Y%m%d-%H%M%S)
kldstat -q -m dtrace || kldload dtraceall
for c in a:vtbd1 b:vtbd2; do
	m="/mnt/h2${c%%:*}"; d="/dev/${c#*:}"
	mount | grep -q " on $m " || mount -t hammer2 "$d@DATA" "$m" || { echo "mount fallito $m"; exit 1; }
done
dtrace -Z -q -x dynvarsize=512m -o "$OUT.dtrace.txt" -n '
self int sp;
self long seq;
self int inpin;
self struct vnode *pinv;
long gseq;
long hs[struct vnode *];
int dev[struct vnode *];
long pseq[struct vnode *, long];
long hdr[long];
fbt::hammer2_vfs_sync_pmp:entry /self->sp == 0/ { gseq++; self->seq = gseq; @n["sync di primo livello"] = count(); }
fbt::hammer2_vfs_sync_pmp:entry { self->sp++; }
fbt::hammer2_vfs_sync_pmp:return /self->sp/ { self->sp--; }
fbt::hammer2_vfs_sync_pmp:return /self->sp == 0/ { self->seq = 0; }

fbt::hammer2_chain_setcheck:entry, fbt::hammer2_chain_modify:entry
{
	this->c = (hammer2_chain_t *)arg0;
	this->ind = this->c->bref.type == 2 && (this->c->bref.data_off & 0x3f) == 14;
	this->v = this->c->hmp->devvp;
	this->b = (long)(this->c->bref.data_off & ~0x3fULL);
}
fbt::hammer2_chain_setcheck:entry
/this->ind && !(this->c->flags & 0x4) && self->seq/
{ dev[this->v] = 1; @n["setcheck SYNC"] = count(); }
fbt::hammer2_chain_setcheck:entry
/this->ind && !(this->c->flags & 0x4) && self->seq && pseq[this->v, this->b] == 0/
{ pseq[this->v, this->b] = self->seq; }
fbt::hammer2_chain_modify:entry
/this->ind && pseq[this->v, this->b] != 0 && hdr[pseq[this->v, this->b]] == 0/
{ pseq[this->v, this->b] = 0; @n["superati prima dell intestazione del loro sync"] = count(); }
fbt::_hammer2_chain_delete_helper:entry
{
	this->d = (hammer2_chain_t *)arg1;
	this->dind = this->d->bref.type == 2 && (this->d->bref.data_off & 0x3f) == 14;
	this->dv = this->d->hmp->devvp;
	this->db = (long)(this->d->bref.data_off & ~0x3fULL);
}
fbt::_hammer2_chain_delete_helper:entry
/this->dind && pseq[this->dv, this->db] != 0 && hdr[pseq[this->dv, this->db]] == 0/
{ pseq[this->dv, this->db] = 0; @n["cancellati prima dell intestazione del loro sync"] = count(); }

fbt::hammer2_io_flush_pinned:entry
{ self->inpin = 1; self->pinv = ((hammer2_dev_t *)arg0)->devvp; }
fbt::hammer2_io_flush_pinned:return { self->inpin = 0; }
fbt::g_io_request:entry
/self->inpin && args[0]->bio_cmd == 0x02/
{
	this->pq = (long)args[0]->bio_offset;
	pseq[self->pinv, this->pq] = 0; pseq[self->pinv, this->pq + 0x4000] = 0;
	pseq[self->pinv, this->pq + 0x8000] = 0; pseq[self->pinv, this->pq + 0xc000] = 0;
	@n["scritture di flush_pinned"] = count();
}

fbt::bufwrite:entry
{ this->h = 0; this->w = args[0]->b_vp; this->q = (long)(args[0]->b_lblkno * 512); }
fbt::bufwrite:entry
/dev[this->w] && args[0]->b_bcount == 65536 && (args[0]->b_lblkno == 0 || args[0]->b_lblkno == 4194304 ||
  args[0]->b_lblkno == 8388608 || args[0]->b_lblkno == 12582912)/
{ this->h = 1; hs[this->w]++; @n["intestazioni"] = count(); }
fbt::bufwrite:entry
/this->h && self->seq/
{ hdr[self->seq] = hs[this->w]; }
fbt::bufwrite:entry
/this->h && !self->seq/
{ @n["Q9c intestazioni scritte fuori da un sync con seq"] = count(); }
fbt::bufwrite:entry
/dev[this->w] && !this->h && args[0]->b_bcount != 65536/
{ @n["scritture NON da 64 KiB (non controllate)"] = count(); }
fbt::bufwrite:entry
/dev[this->w] && !this->h/
{
	this->s0 = pseq[this->w, this->q]; this->s1 = pseq[this->w, this->q + 0x4000];
	this->s2 = pseq[this->w, this->q + 0x8000]; this->s3 = pseq[this->w, this->q + 0xc000];
	this->t = (this->s0 && hdr[this->s0]) ? this->s0 : (this->s1 && hdr[this->s1]) ? this->s1 :
	    (this->s2 && hdr[this->s2]) ? this->s2 : (this->s3 && hdr[this->s3]) ? this->s3 : 0;
}
fbt::bufwrite:entry
/dev[this->w] && !this->h && this->t/
{
	@n["TARDI9"] = count();
	@rit["TARDI9: intestazioni dopo quella del suo sync"] = quantize(hs[this->w] - hdr[this->t]);
	@st[stack(12)] = count();
	printf("TARDI9 %d buffer %x sync %d intestazione-del-sync %d scritte %d\n", timestamp / 1000, this->q,
	    this->t, hdr[this->t], hs[this->w]);
}
fbt::bufwrite:entry
/dev[this->w] && !this->h/
{
	pseq[this->w, this->q] = 0; pseq[this->w, this->q + 0x4000] = 0;
	pseq[this->w, this->q + 0x8000] = 0; pseq[this->w, this->q + 0xc000] = 0;
}
tick-1s /++n == '"$SEC"'/ { exit(0); }
END { printa("%-55s %@d\n", @n); printa(@rit); trunc(@st, 4); printa(@st); }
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
grep -v '^TARDI9 ' "$OUT.dtrace.txt"
echo "righe TARDI9: $(grep -c '^TARDI9 ' "$OUT.dtrace.txt")"
grep '^TARDI9 ' "$OUT.dtrace.txt" | head -8
