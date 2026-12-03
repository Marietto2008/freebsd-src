#!/bin/sh
# misura_scan3.sh -- (corsa 3: attribuzione esatta per stack) DENTRO la VM: misura del kernel #11 (scansione registrata del flush, parere di Opus §5).
#   I  invariante: a ogni hammer2_flush_recurse il figlio e' ancora nell'albero (ONRBTREE 0x4000) e il suo
#      genitore e' quello in scansione (info->parent). Una ripresa da un nodo tolto lo violerebbe.
#   E  esposizione: hammer2_chain_rbremove con una scansione del genitore in corso (scan_inprog != NULL), e
#      quante volte il nodo tolto e' proprio il prossimo della scansione piu' recente.
#   A  vfs.hammer2.scan_advanced prima e dopo (ogni scansione fatta avanzare dalla correzione).
# Carico = crash_carico.sh, senza crash; i marcatori vanno su stdout del carico, salvati per la verifica dopo.
# Uso: sh misura_scan.sh [secondi] [giro-fittizio]   [claude 25/11/2026]
set -u
SEC=${1:-600}
GIRO=${2:-9991}
G=/root/g0
OUT=$G/crash/scan3-$(date +%Y%m%d-%H%M%S)
kldstat -q -m dtrace || kldload dtraceall
for c in a:vtbd1 b:vtbd2; do
	m="/mnt/h2${c%%:*}"; d="/dev/${c#*:}"
	mount | grep -q " on $m " || mount -t hammer2 "$d@DATA" "$m" || { echo "mount fallito $m"; exit 1; }
done
A0=$(sysctl -n vfs.hammer2.scan_advanced)
dtrace -q -o "$OUT.dtrace.txt" -n '
fbt::hammer2_flush_recurse:entry
{
	this->c = (hammer2_chain_t *)arg0;
	this->p = ((struct hammer2_flush_info *)arg1)->parent;
	@n["I visite del flush (flush_recurse)"] = count();
}
fbt::hammer2_flush_recurse:entry
/(this->c->flags & 0x4000) == 0 || this->c->parent != this->p/
{
	@n["I VIOLAZIONI"] = count();
	printf("VIOLAZIONE %d figlio %p flags %x parent %p atteso %p\n", timestamp / 1000, this->c,
	    this->c->flags, this->c->parent, this->p);
}
fbt::hammer2_chain_rbremove:entry
{ @n["E rbremove totali"] = count(); }
fbt::hammer2_chain_rbremove:entry
/((hammer2_chain_t *)arg0)->core.scan_inprog != NULL/
{ @n["E rbremove con scansione del genitore in corso"] = count(); }
fbt::hammer2_chain_rbremove:entry
/((hammer2_chain_t *)arg0)->core.scan_inprog != NULL &&
 ((hammer2_chain_t *)arg0)->core.scan_inprog->node == (hammer2_chain_t *)arg1/
{ @n["E rbremove del PROSSIMO della scansione piu recente"] = count(); }
fbt::hammer2_flush:entry { self->fl++; }
fbt::hammer2_flush:return /self->fl/ { self->fl--; }
fbt::hammer2_chain_rbremove:entry
/((hammer2_chain_t *)arg0)->core.scan_inprog != NULL && self->fl/
{ @n["Q1 con scansione in corso, STESSO thread del flush"] = count(); }
fbt::hammer2_chain_rbremove:entry
/((hammer2_chain_t *)arg0)->core.scan_inprog != NULL && !self->fl/
{ @n["Q2 con scansione in corso, ALTRO thread"] = count(); @f[stack(12)] = count(); }
fbt::hammer2_chain_rbremove:entry
/((hammer2_chain_t *)arg0)->core.scan_inprog != NULL && self->fl &&
 ((hammer2_chain_t *)arg0)->core.scan_inprog->node == (hammer2_chain_t *)arg1/
{ @n["Q3 PROSSIMO della scansione, stesso thread"] = count(); }
fbt::hammer2_chain_rbremove:entry
/((hammer2_chain_t *)arg0)->core.scan_inprog != NULL/
{
	this->s = (uintptr_t)((hammer2_chain_t *)arg0)->core.scan_inprog;
	this->k0 = (uintptr_t)curthread->td_kstack;
	this->k1 = this->k0 + curthread->td_kstack_pages * 4096;
	this->mio = (this->s >= this->k0 && this->s < this->k1);
}
fbt::hammer2_chain_rbremove:entry
/((hammer2_chain_t *)arg0)->core.scan_inprog != NULL && this->mio/
{ @n["R1 scansione sullo stack del thread che rimuove"] = count(); }
fbt::hammer2_chain_rbremove:entry
/((hammer2_chain_t *)arg0)->core.scan_inprog != NULL && !this->mio/
{ @n["R1 scansione di UN ALTRO thread"] = count(); @g[execname, stack(14)] = count(); }
fbt::hammer2_chain_rbremove:entry
/((hammer2_chain_t *)arg0)->core.scan_inprog != NULL &&
 ((hammer2_chain_t *)arg0)->core.scan_inprog->link != NULL/
{ @n["R2 due o piu scansioni sullo stesso genitore"] = count(); }
tick-1s /++n == '"$SEC"'/ { exit(0); }
END { printa("%-55s %@d\n", @n); trunc(@f, 5); printa(@f); trunc(@g, 5); printa(@g); }
' &
DT=$!
sleep 3
sh "$G/crash_carico.sh" "$GIRO" > "$OUT.marcatori-grezzi.txt" 2>&1 &
CARICO=$!
wait $DT
kill $CARICO 2>/dev/null
pkill -f '^/root/g0/src/fsx/fsx -q -S 0' ; pkill -f '^/bin/sh -c while :; do cp -R' ; pkill -f '^/bin/sh -c while :; do hammer2 bulkfree'
pkill -x fsx; sleep 3
A1=$(sysctl -n vfs.hammer2.scan_advanced)
echo "A scan_advanced prima $A0 dopo $A1 delta $((A1 - A0))" | tee -a "$OUT.dtrace.txt"
for m in /mnt/h2a /mnt/h2b; do umount "$m" || echo "SMONTAGGIO FALLITO $m"; done
echo "registro: $OUT.dtrace.txt"
cat "$OUT.dtrace.txt"
