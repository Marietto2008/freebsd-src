#!/bin/sh
# misura_bulkfree.sh -- DENTRO la VM: misura del kernel #13 (bulkfree libera 10->00 solo dopo 4 intestazioni).
# Per ogni dispositivo (devvp) conta le intestazioni davvero scritte (bufwrite 64 KiB a 0/2/4/6 GiB) fra il
# ritorno della fotografia di bulkfree precedente e l'ingresso della successiva (d), e la confronta con la
# decisione del kernel (freeok = arg3 di hammer2_bulkfree_pass). Previsioni: registri/.../PREVISIONI-k13.txt.
# Carico = crash_carico.sh, senza crash. Uso: sh misura_bulkfree.sh [secondi] [giro-fittizio]   [claude 25/11/2026]
set -u
SEC=${1:-600}
GIRO=${2:-9995}
G=/root/g0
OUT=$G/crash/bulkfree-$(date +%Y%m%d-%H%M%S)
kldstat -q -m dtrace || kldload dtraceall
for c in a:vtbd1 b:vtbd2; do
	m="/mnt/h2${c%%:*}"; d="/dev/${c#*:}"
	mount | grep -q " on $m " || mount -t hammer2 "$d@DATA" "$m" || { echo "mount fallito $m"; exit 1; }
done
dtrace -q -x dynvarsize=32m -o "$OUT.dtrace.txt" -n '
self struct vnode *v;
self int d;
self int primo;
long h[struct vnode *];
long snap[struct vnode *];
int visto[struct vnode *];
int dev[struct vnode *];
fbt::bufwrite:entry
/dev[args[0]->b_vp] && args[0]->b_bcount == 65536 && (args[0]->b_lblkno == 0 || args[0]->b_lblkno == 4194304 ||
  args[0]->b_lblkno == 8388608 || args[0]->b_lblkno == 12582912)/
{ h[args[0]->b_vp]++; @n["H intestazioni scritte"] = count(); }
fbt::hammer2_chain_bulksnap:return
/self->v/
{ snap[self->v] = h[self->v]; visto[self->v] = 1; }
fbt::hammer2_chain_bulksnap:entry
{
	self->v = ((hammer2_dev_t *)arg0)->devvp;
	dev[self->v] = 1;
	self->d = h[self->v] - snap[self->v];
	self->primo = visto[self->v] == 0;
}
fbt::hammer2_bulkfree_pass:entry
/self->v && self->primo/
{ @n["P passaggi scartati (primo per dispositivo)"] = count(); }
fbt::hammer2_bulkfree_pass:entry
/self->v && !self->primo/
{
	@n["P passaggi"] = count();
	@f[arg3, self->d < 4 ? "d<4" : "d>=4"] = count();
	printf("%d P dev %p freeok %d d %d\n", timestamp / 1000, self->v, arg3, self->d);
}
fbt::hammer2_bulkfree_pass:entry
/self->v && !self->primo && arg3 == 1 && self->d < 4/
{ @n["B1 VIOLAZIONI freeok=1 con d<4"] = count(); }
fbt::hammer2_bulkfree_pass:entry
/self->v && !self->primo && arg3 == 0 && self->d >= 5/
{ @n["B2 DISACCORDI freeok=0 con d>=5"] = count(); }
fbt::hammer2_bulkfree_pass:return
/self->v/
{ self->v = 0; self->d = 0; self->primo = 0; }
tick-1s /++n == '"$SEC"'/ { exit(0); }
END { printa("%-50s %@d\n", @n); printf("freeok / d:\n"); printa("  freeok=%d %s  %@d\n", @f); }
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
grep -v ' P dev ' "$OUT.dtrace.txt"
