#!/bin/sh
# traccia_dk1.sh -- D-K1, dentro la VM: DTrace sul percorso di scrittura dei dati di hammer2 mentre gira
# prova_dk1_conta.sh 1 (gia' copiato in /root/prova_dk1_conta.sh). Uscita: /root/dk1-traccia.txt.   [claude 30/11/2026]
set -u
kldstat -q -m dtrace || kldload dtraceall
cat > /root/dk1.d <<'FINE_D'
#pragma D option quiet
#pragma D option bufsize=64m
#pragma D option dynvarsize=32m
fbt::hammer2_assign_physical:entry
{ printf("%d ASSIGN inum=%x lbase=%x pblk=%d comp=%x check=%x\n", timestamp, args[0]->meta.inum, arg2, arg3,
    args[0]->meta.comp_algo, args[0]->meta.check_algo); }
fbt::hammer2_assign_physical:return { printf("%d ASSIGN> chain=%p\n", timestamp, (void *)arg1); }
fbt::hammer2_dedup_lookup:return { printf("%d DEDUP_LOOKUP -> %x\n", timestamp, arg1); }
fbt::hammer2_chain_modify:entry /args[0]->bref.type == 3/
{ self->c = args[0];
  printf("%d MODIFY< off=%x flags=%x meth=%x mtid=%x dedup=%x mflags=%x\n", timestamp, args[0]->bref.data_off,
    args[0]->flags, args[0]->bref.methods, args[0]->bref.modify_tid, arg2, arg3); }
fbt::hammer2_chain_modify:return /self->c/
{ printf("%d MODIFY> off=%x flags=%x meth=%x rv=%d\n", timestamp, self->c->bref.data_off, self->c->flags,
    self->c->bref.methods, arg1); self->c = 0; }
fbt::hammer2_chain_resize:entry { printf("%d RESIZE off=%x radix=%d\n", timestamp, args[0]->bref.data_off, arg3); }
fbt::hammer2_io_newnz:entry { printf("%d NEWNZ off=%x size=%d\n", timestamp, arg2, arg3); }
fbt::hammer2_write_bp:entry { printf("%d WRITE_BP off=%x bytes=%d pblk=%d\n", timestamp, args[0]->bref.data_off,
    args[0]->bytes, arg3); }
fbt::hammer2_strategy:entry /args[0]->a_bp->b_iocmd == BIO_WRITE/
{ printf("%d STRATEGY_WRITE off=%x bcount=%d tail=%x\n", timestamp, args[0]->a_bp->b_offset,
    args[0]->a_bp->b_bcount, *(uint32_t *)(args[0]->a_bp->b_data + args[0]->a_bp->b_bcount - 4)); }
fbt::hammer2_chain_setcheck:entry { printf("%d SETCHECK off=%x meth=%x\n", timestamp, args[0]->bref.data_off,
    args[0]->bref.methods); }
fbt::hammer2_io_bdwrite:entry,fbt::hammer2_io_bawrite:entry,fbt::hammer2_io_bwrite:entry
{ printf("%d %s dio=%p\n", timestamp, probefunc, (void *)*args[0]); }
fbt::bufwrite:entry /args[0]->b_bcount == 65536 && args[0]->b_lblkno == args[0]->b_blkno/
{ printf("%d BUFWRITE blkno=%x off=%x tail=%x\n", timestamp, args[0]->b_blkno, args[0]->b_blkno * 512,
    *(uint32_t *)(args[0]->b_data + 65532)); }
FINE_D
dtrace -s /root/dk1.d -o /root/dk1-traccia.txt &
P=$!
sleep 8
sh /root/${PROVA:-prova_dk1_conta.sh 1}
sleep 2
kill -TERM $P
wait $P
wc -l < /root/dk1-traccia.txt
