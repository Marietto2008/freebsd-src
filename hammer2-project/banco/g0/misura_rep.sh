#!/bin/sh
# misura_rep.sh -- DENTRO la VM: misura del kernel #12 (lock h2_rep della reptrack in hammer2_chain_repparent).
#   N  inizializzazioni di h2_rep (strada lenta di repparent: il genitore non si e' lasciato prendere subito)
#   K  quante trovano nella memoria dello stack il bit LO_INITIALIZED (0x10000) gia' acceso: ognuna sarebbe stata
#      il panic «already initialized» col kernel #11 (SX_NEW ora salta il controllo)
#   C  hammer2_chain_repchange con una reptrack attaccata (-Z: la sonda puo' mancare se la funzione e' inline)
# Carico = crash_carico.sh, senza crash. Uso: sh misura_rep.sh [secondi] [giro-fittizio]   [claude 25/11/2026]
set -u
SEC=${1:-600}
GIRO=${2:-9994}
G=/root/g0
OUT=$G/crash/rep-$(date +%Y%m%d-%H%M%S)
kldstat -q -m dtrace || kldload dtraceall
for c in a:vtbd1 b:vtbd2; do
	m="/mnt/h2${c%%:*}"; d="/dev/${c#*:}"
	mount | grep -q " on $m " || mount -t hammer2 "$d@DATA" "$m" || { echo "mount fallito $m"; exit 1; }
done
dtrace -Z -q -o "$OUT.dtrace.txt" -n '
fbt::sx_init_flags:entry
/stringof(arg1) == "h2_rep"/
{
	this->lo = &((struct sx *)arg0)->lock_object;
	@n["N inizializzazioni di h2_rep"] = count();
}
fbt::sx_init_flags:entry
/stringof(arg1) == "h2_rep" && (this->lo->lo_flags & 0x10000)/
{
	@n["K con LO_INITIALIZED gia acceso (panic col #11)"] = count();
	printf("K %d lock %p lo_flags %x\n", timestamp / 1000, arg0, this->lo->lo_flags);
}
fbt::hammer2_chain_repchange:entry
{ @n["C repchange chiamate"] = count(); }
fbt::hammer2_chain_repchange:entry
/((hammer2_chain_t *)arg1)->core.reptrack != NULL/
{ @n["C repchange con reptrack attaccata"] = count(); }
tick-1s /++n == '"$SEC"'/ { exit(0); }
END { printa("%-55s %@d\n", @n); }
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
cat "$OUT.dtrace.txt"
