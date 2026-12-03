#!/bin/sh
# soak.sh -- §5.2 «Soak» della brief, DENTRO la VM con radice HAMMER2: GIRI x (buildworld+buildkernel -jJ su /usr/src
# della radice, periodic daily con 160.clean-hammer2, make cleanworld), e intanto bulkfree / ogni 15 minuti.
# Registri in /var/log/soak (diario + un file per passo).   [claude 02/12/2026]
#
#   sh soak.sh [GIRI=3] [J=8]      (lanciato con daemon: sopravvive alla chiusura di ssh)
set -u
L=/var/log/soak
mkdir -p "$L"
GIRI=${1:-3}
J=${2:-8}
spazio() { df -k / | awk 'NR==2 {printf "usati_kb=%s liberi_kb=%s", $3, $4}'; }
d() { echo "$(date '+%F %T') $*" >> "$L/diario"; }

d "inizio giri=$GIRI j=$J $(uname -v | awk '{print $4}') $(spazio)"
(
	n=0
	while :; do
		sleep 900
		n=$((n + 1))
		t=$(date +%s)
		/sbin/hammer2 bulkfree / > "$L/bulkfree-$n.txt" 2>&1
		d "bulkfree $n rc=$? $(( $(date +%s) - t ))s $(spazio)"
	done
) &
BF=$!

i=1
while [ "$i" -le "$GIRI" ]; do
	t=$(date +%s)
	d "giro $i build inizio $(spazio)"
	make -C /usr/src -j"$J" buildworld buildkernel KERNCONF=GENERIC > "$L/build-$i.log" 2>&1
	rc=$?
	d "giro $i build rc=$rc $(( $(date +%s) - t ))s $(spazio)"
	[ "$rc" = 0 ] || break
	periodic daily > "$L/periodic-$i.txt" 2>&1
	d "giro $i periodic rc=$? $(spazio)"
	t=$(date +%s)
	make -C /usr/src cleanworld > "$L/cleanworld-$i.log" 2>&1
	d "giro $i cleanworld rc=$? $(( $(date +%s) - t ))s $(spazio)"
	i=$((i + 1))
done

kill "$BF"
for k in 1 2; do
	/sbin/hammer2 bulkfree / > "$L/bulkfree-finale-$k.txt" 2>&1
	d "bulkfree finale $k rc=$? $(spazio)"
done
d "fine"
