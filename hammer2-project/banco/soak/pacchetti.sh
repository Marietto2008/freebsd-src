#!/bin/sh
# pacchetti.sh -- seconda meta' del soak (brief 5.2), DENTRO la VM con radice HAMMER2: pacchetti dai port con tutte le
# dipendenze, make clean dopo ciascuno, bulkfree / ogni 15 minuti, due bulkfree finali.
# Diario in /var/log/soak/pacchetti-diario.   [claude 03/12/2026]
set -u
L=/var/log/soak
mkdir -p "$L"
D=$L/pacchetti-diario
PORTS=${PORTS:-ports-mgmt/pkg shells/bash sysutils/tmux editors/vim devel/git www/nginx devel/cmake-core}
spazio() { df -k / | awk 'NR==2 {printf "usati_kb=%s liberi_kb=%s", $3, $4}'; }
d() { echo "$(date '+%F %T') $*" >> "$D"; }
d "inizio $(uname -v | awk '{print $4}') $(spazio) port: $PORTS"
(
	n=0
	while :; do
		sleep 900
		n=$((n + 1)); t=$(date +%s)
		/sbin/hammer2 bulkfree / > "$L/pkg-bulkfree-$n.txt" 2>&1
		d "bulkfree $n rc=$? $(( $(date +%s) - t ))s $(spazio)"
	done
) &
BF=$!
for p in $PORTS; do
	n=$(echo "$p" | tr / _)
	t=$(date +%s)
	d "$p inizio $(spazio)"
	make -C "/usr/ports/$p" BATCH=yes MAKE_JOBS_NUMBER=8 package-recursive > "$L/pkg-$n.log" 2>&1
	d "$p package rc=$? $(( $(date +%s) - t ))s $(spazio)"
	make -C "/usr/ports/$p" BATCH=yes clean-depends clean > "$L/pkg-$n-clean.log" 2>&1
	d "$p clean rc=$? $(spazio)"
done
kill "$BF"
for k in 1 2; do
	/sbin/hammer2 bulkfree / > "$L/pkg-bulkfree-finale-$k.txt" 2>&1
	d "bulkfree finale $k rc=$? $(spazio)"
done
d "pacchetti: $(ls /usr/ports/packages/All 2>/dev/null | wc -l | tr -d ' '); installati: $(pkg info 2>/dev/null | wc -l | tr -d ' ')"
d "fine"
