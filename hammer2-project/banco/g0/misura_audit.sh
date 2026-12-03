#!/bin/sh
# misura_audit.sh -- DENTRO la VM: carico di crash_carico.sh senza crash e contatori del rilevatore dell'ordine del
# kernel #16 (vfs.hammer2.audit_*). Le righe «audit:» vanno in console. Uso: sh misura_audit.sh [secondi] [giro]
# [claude 25/11/2026]
set -u
SEC=${1:-300}
GIRO=${2:-9978}
G=/root/g0
for c in a:vtbd1 b:vtbd2; do
	m="/mnt/h2${c%%:*}"; d="/dev/${c#*:}"
	mount | grep -q " on $m " || mount -t hammer2 "$d@DATA" "$m" || { echo "mount fallito $m"; exit 1; }
done
sysctl vfs.hammer2.audit_checked vfs.hammer2.audit_held_dirty vfs.hammer2.audit_delwri vfs.hammer2.audit_dropped vfs.hammer2.audit_ondisk vfs.hammer2.audit_missing vfs.hammer2.dio_pinned_writes
sh "$G/crash_carico.sh" "$GIRO" > /dev/null 2>&1 &
CARICO=$!
sleep "$SEC"
kill $CARICO 2>/dev/null
pkill -f '^/root/g0/src/fsx/fsx -q -S 0' ; pkill -f '^/bin/sh -c while :; do cp -R' ; pkill -f '^/bin/sh -c while :; do hammer2 bulkfree'
pkill -x fsx; sleep 5
for m in /mnt/h2a /mnt/h2b; do
	umount "$m" 2>/dev/null || { sleep 5; umount "$m" || echo "SMONTAGGIO FALLITO $m"; }
done
echo "dopo:"
sysctl vfs.hammer2.audit_checked vfs.hammer2.audit_held_dirty vfs.hammer2.audit_delwri vfs.hammer2.audit_dropped vfs.hammer2.audit_ondisk vfs.hammer2.audit_missing vfs.hammer2.dio_pinned_writes
