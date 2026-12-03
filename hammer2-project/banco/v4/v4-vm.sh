#!/bin/sh
# v4-vm.sh -- V4 (brief §6), inside the VM whose root is HAMMER2: snapshots of the busy, live root.
#
#   sh v4-vm.sh carico [secondi]	load + snapshots; diary in /var/v4/diario, snapshot times in /var/v4/snap.txt
#   sh v4-vm.sh verifica		mount every snapshot read-only and check it with v4 verifica
#
# Load: v4 carico (8 workers, 64 KiB blocks, in-place writes, appends, rename-replace, fsync) on /v4, plus a
# copy loop (tar of /usr/lib and /usr/share, or of V4COPIA under /usr, into /v4copy/N) for metadata churn.  Every 15 s a snapshot of the
# root PFS, alternating `hammer2 snapshot / ROOT.v4-N` and `hammer2be create v4-N` (the same ioctl, two front
# ends); both are boot environments afterwards.  Each snapshot is bracketed by `v4 ora` (t0 before, t1 after).
# [claude 03/12/2026]
set -u
V=${V4DIR:-/var/v4}	# V4DIR: e.g. a tmpfs copy when the volume is full
B=/root/v4
D=$V/diario
say() { echo "$(date '+%F %T') $*" >> "$D"; }
case "${1:-}" in
carico)
	S=${2:-1500}
	mkdir -p "$V/log" /v4 /v4copy
	: > "$V/snap.txt"
	say "carico $S s: v4 carico 8 worker + copie di /usr"
	$B carico /v4 "$V/log" 8 "$S" >> "$D" 2>&1 &
	cp=$!
	( i=0; while kill -0 $cp 2>/dev/null; do i=$((i + 1)); mkdir -p /v4copy/$i
	  tar -cf - -C /usr ${V4COPIA:-lib share} 2>/dev/null | tar -xf - -C /v4copy/$i 2>/dev/null; done; echo "copie $i" >> "$D" ) &
	n=0
	while kill -0 $cp 2>/dev/null; do
		sleep 15
		kill -0 $cp 2>/dev/null || break
		n=$((n + 1)); nome=$(printf 'v4-%03d' $n)
		t0=$($B ora)
		if [ $((n % 2)) -eq 1 ]; then out=$(hammer2 snapshot / "ROOT.$nome" 2>&1); rc=$?; via=hammer2
		else out=$(hammer2be create "$nome" 2>&1); rc=$?; via=hammer2be; fi
		t1=$($B ora)
		echo "ROOT.$nome $t0 $t1 $rc $via" >> "$V/snap.txt"
		[ $rc -eq 0 ] || say "snapshot $nome rc=$rc: $out"
	done
	wait
	say "carico finito: $n snapshot"
	;;
verifica)
	S=${V4MNT:-/mnt/v4s}; mkdir -p "$S"
	tot=0; ko=0
	while read -r nome t0 t1 rc via; do
		[ "$rc" = 0 ] || continue
		tot=$((tot + 1))
		if ! mount -t hammer2 -o ro "$(mount -p | awk '$2 == "/" {sub(/@.*/, "", $1); print $1}')@$nome" "$S" 2>> "$D"; then
			say "VERIFICA $nome: mount fallito"; ko=$((ko + 1)); continue
		fi
		r=$($B verifica "$S/v4" "$V/log" "$t0" "$t1" 2>&1); e=$?
		echo "$r" | grep ERRORE | head -20 >> "$D"
		say "VERIFICA $nome ($via, $(( (t1 - t0) / 1000000 )) ms): rc=$e $(echo "$r" | tail -1)"
		[ $e -eq 0 ] || ko=$((ko + 1))
		umount "$S" 2>> "$D" || say "umount $nome fallito"
	done < "$V/snap.txt"
	say "verifica finita: $tot snapshot, $ko non coerenti"
	;;
*) sed -n '2,6p' "$0"; exit 2 ;;
esac
