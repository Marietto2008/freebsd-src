#!/bin/sh
# v8-vm.sh -- V8 (brief §6), inside the VM: bulkfree runtime and memory, and what a user notices meanwhile.
#
#   sh v8-vm.sh bulkfree <mountpoint> <label>
#	one `hammer2 bulkfree`: wall and system time (time -l), the kernel's "bulkfree buffer" and "pass" lines,
#	peak of the HAMMER2 malloc type (vmstat -m, every 0.5 s), free memory before and lowest during
#   sh v8-vm.sh sonda <mountpoint> <label> <seconds>
#	v8sonda misura for <seconds> on <mountpoint>/v8sonda with no bulkfree (the reference)
#   sh v8-vm.sh insieme <mountpoint> <label>
#	v8sonda misura for the whole length of one bulkfree, started together
# Results under /var/v8/<label>.*; one summary line per run in /var/v8/riassunto.   [claude 03/12/2026]
set -u
O=/var/v8
mkdir -p "$O"
mem_h2() { vmstat -m | awk '$1 ~ /^hammer2/ || $1 ~ /^HAMMER2/ {s += $3} END {print s + 0}'; }	# bytes (vmstat -m reports bytes)
freekb() { echo $(( $(sysctl -n vm.stats.vm.v_free_count) * $(sysctl -n hw.pagesize) / 1024 )); }
bulkfree() {	# mountpoint label
	M=$1; L=$2
	n0=$(dmesg | wc -l)
	m0=$(mem_h2); f0=$(freekb)
	/usr/bin/time -l /sbin/hammer2 bulkfree "$M" > "$O/$L.bulkfree" 2> "$O/$L.time" &
	p=$!
	mmax=$m0; fmin=$f0
	while kill -0 $p 2>/dev/null; do
		m=$(mem_h2); f=$(freekb)
		[ "$m" -gt "$mmax" ] && mmax=$m
		[ "$f" -lt "$fmin" ] && fmin=$f
		sleep 0.5
	done
	wait $p; rc=$?
	dmesg | tail -n +$((n0 + 1)) | grep -i -E 'bulkfree|pass ' > "$O/$L.dmesg"
	real=$(awk '/real/ {print $1}' "$O/$L.time"); sys=$(awk '/real/ {print $5}' "$O/$L.time")
	echo "$(date '+%F %T') $L bulkfree rc=$rc real=${real}s sys=${sys}s hammer2_malloc_B=$m0->$mmax free_KiB=$f0 min=$fmin $(tr '\n' ' ' < "$O/$L.dmesg")" >> "$O/riassunto"
	tail -1 "$O/riassunto"
}
case "${1:-}" in
bulkfree) bulkfree "$2" "$3" ;;
sonda)
	/root/v8sonda misura "$2/v8sonda" 100 "$4" > "$O/$3.lat" 2> "$O/$3.sonda"
	echo "$(date '+%F %T') $3 sonda $4 s: $(tr '\n' ';' < "$O/$3.sonda")" >> "$O/riassunto"; tail -1 "$O/riassunto" ;;
insieme)
	/root/v8sonda misura "$2/v8sonda" 100 100000 > "$O/$3.lat" 2> "$O/$3.sonda" &
	s=$!
	sleep 2
	bulkfree "$2" "$3"
	kill -INT $s 2>/dev/null; sleep 1; kill $s 2>/dev/null; wait $s 2>/dev/null
	echo "$(date '+%F %T') $3 sonda durante bulkfree: $(tr '\n' ';' < "$O/$3.sonda")" >> "$O/riassunto"; tail -1 "$O/riassunto" ;;
*) sed -n '2,11p' "$0"; exit 2 ;;
esac
