#!/bin/sh
# v4lungo.sh -- dentro la VM col kernel corretto: la stessa miscela del carico che sul #36 ha dato il panic del vget
# (v4 carico con fsync + copie tar di /usr/lib e /usr/share), ma piu' lunga (default 3600 s) e su un volume dati
# grande: <dir>/v4, copie in <dir>/copia/{0,1,2} riscritte a turno (niente cancellazioni), uno snapshot del PFS e un
# bulkfree ogni 5 minuti per tenere lo spazio sotto controllo, kern.maxvnodes ridotto (default 20000) per far
# riciclare i vnode.  Diario: /var/v4lungo/diario.   [claude 03/12/2026]
#   [COPIA="include"] sh v4lungo.sh <dir> <etichetta-PFS> [secondi] [maxvnodes]   (COPIA: cartelle di /usr da copiare)
set -u
M=${1:?dir}; P=${2:?PFS}; S=${3:-3600}; MV=${4:-20000}
O=/var/v4lungo
mkdir -p "$O/log" "$M/v4" "$M/copia"
D=$O/diario
say() { echo "$(date '+%F %T') $*" >> "$D"; }
say "inizio: $S s su $M ($P), maxvnodes $(sysctl -n kern.maxvnodes) -> $MV, $(uname -v | cut -c1-45)"
sysctl kern.maxvnodes="$MV" > /dev/null
/root/v4 carico "$M/v4" "$O/log" 8 "$S" >> "$D" 2>&1 &
cp=$!
( i=0; while kill -0 $cp 2>/dev/null; do i=$((i + 1)); d=$M/copia/$((i % 3)); mkdir -p "$d"
  tar -cf - -C /usr ${COPIA:-lib share} 2>/dev/null | tar -xf - -C "$d" 2>/dev/null; done; echo "copie $i" >> "$D" ) &
n=0
while kill -0 $cp 2>/dev/null; do
	sleep 150; kill -0 $cp 2>/dev/null || break
	n=$((n + 1))
	if [ $((n % 2)) -eq 1 ]; then
		t=$(date +%s); hammer2 snapshot "$M" "$P.lungo-$n" > /dev/null 2>&1; say "snapshot $P.lungo-$n rc=$? $(( $(date +%s) - t ))s"
	else
		t=$(date +%s); hammer2 bulkfree "$M" > /dev/null 2>&1; say "bulkfree rc=$? $(( $(date +%s) - t ))s $(df -h "$M" | tail -1 | awk '{print $3, $4}')"
	fi
done
wait
say "fine: $(sysctl -n vfs.recycles) vnode riciclati"
