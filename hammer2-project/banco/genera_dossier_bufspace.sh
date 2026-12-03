#!/bin/sh
# genera_dossier_bufspace.sh -- Parte II del dossier sullo stallo del bufspace: estratti AUTOMATICI (con i numeri
# di riga veri) dal nostro albero (FreeBSD main 5ddfe1e + hammer2-root c14bf5afa), da DragonFly master
# (scaricato in scratch/dfly) e dalle uscite di DDB salvate. Stampa su stdout.  [claude 26/11/2026]
set -eu
H=/mnt/linuxulator2/vm/hammer2
S=$H/src/sys
DF=${DF:?cartella con i sorgenti DragonFly scaricati}
R=$H/registri/lunghe-k19-20261126
P0=$H/registri/vm-console-20261126-153723.log

# estrai <file> <riga di partenza>: dalla riga data fino alla prima «}» in colonna 0
estrai() {
	echo
	echo "\`$1\` da riga $2:"
	echo '```c'
	awk -v s="$2" 'NR >= s { printf "%5d  %s\n", NR, $0; if (NR > s && $0 ~ /^}/) exit }' "$1"
	echo '```'
}
# righe <file> <da> <a>
righe() {
	echo
	echo "\`$1\` righe $2-$3:"
	echo '```c'
	awk -v a="$2" -v b="$3" 'NR >= a && NR <= b { printf "%5d  %s\n", NR, $0 }' "$1"
	echo '```'
}
riga_di() { /usr/bin/grep -n -E "$2" "$1" | head -1 | cut -d: -f1; }

echo "# Parte II -- estratti automatici"
echo
echo "## II.1 FreeBSD: buffer cache (sys/kern/vfs_bio.c)"
F=$S/kern/vfs_bio.c
righe $F $(( $(riga_di $F '^bufspace_wait\(') - 8 )) $(( $(riga_di $F '^bufspace_wait\(') + 50 ))
estrai $F $(( $(riga_di $F '^bufspace_reserve\(') - 1 ))
estrai $F $(( $(riga_di $F '^getnewbuf\(') - 1 ))
righe $F $(( $(riga_di $F 'maxbufspace = \(long\)nbuf \* BKVASIZE') - 12 )) $(( $(riga_di $F 'maxbufspace = \(long\)nbuf \* BKVASIZE') + 45 ))
righe $F $(( $(riga_di $F 'curproc == bufdaemonproc\) \{') - 40 )) $(( $(riga_di $F 'curproc == bufdaemonproc\) \{') + 22 ))
estrai $F $(( $(riga_di $F '^waitrunningbufspace\(') - 1 ))
estrai $F $(( $(riga_di $F '^bwillwrite\(') - 1 ))
estrai $F $(( $(riga_di $F '^buf_dirty_count_severe\(') - 1 ))
righe $F $(( $(riga_di $F '^bufwrite\(') - 1 )) $(( $(riga_di $F '^bufwrite\(') + 75 ))

echo
echo "## II.2 Il port: HAMMER2 (sys/fs/hammer2)"
F=$S/fs/hammer2/hammer2_strategy.c
righe $F $(( $(riga_di $F '^hammer2_strategy\(') - 1 )) $(( $(riga_di $F '^hammer2_strategy\(') + 24 ))
righe $F $(( $(riga_di $F '^hammer2_strategy_write\(') - 1 )) $(( $(riga_di $F '^hammer2_strategy_write\(') + 64 ))
estrai $F $(( $(riga_di $F '^hammer2_dedup_lookup\(') - 1 ))
F=$S/fs/hammer2/hammer2_io.c
righe $F $(( $(riga_di $F '^hammer2_bread\(') - 1 )) $(( $(riga_di $F '^hammer2_bread\(') + 110 ))
F=$S/fs/hammer2/hammer2_vnops.c
righe $F $(( $(riga_di $F '^hammer2_write_file\(') - 1 )) $(( $(riga_di $F '^hammer2_write_file\(') + 190 ))

echo
echo "## II.3 DragonFly master (scaricato il 26/11/2026)"
F=$DF/hammer2_vnops.c
righe $F $(( $(riga_di $F 'bwillwrite\(HAMMER2_PBUFSIZE\)') - 14 )) $(( $(riga_di $F 'bwillwrite\(HAMMER2_PBUFSIZE\)') + 4 ))
righe $F $(( $(riga_di $F 'bheavy\(bp\)') - 12 )) $(( $(riga_di $F 'bheavy\(bp\)') + 2 ))
F=$DF/vfs_bio.c
righe $F $(( $(riga_di $F '^bd_heatup\(') - 12 )) $(( $(riga_di $F '^bd_wait\(') + 40 ))
righe $F $(( $(riga_di $F '^bheavy\(') - 7 )) $(( $(riga_di $F '^bheavy\(') + 12 ))
righe $F $(( $(riga_di $F '^getnewbuf\(') - 30 )) $(( $(riga_di $F '^getnewbuf\(') + 10 ))
righe $F $(( $(riga_di $F 'if \(blkflags & GETBLK_BHEAVY\)') - 3 )) $(( $(riga_di $F 'if \(blkflags & GETBLK_BHEAVY\)') + 25 ))
righe $F $(( $(riga_di $F '^buf_daemon1\(') - 1 )) $(( $(riga_di $F '^buf_daemon_hw\(') + 8 ))

echo
echo "## II.4 DDB, primo stallo (panic deadlkres, 26/11 ~18:30, kernel #19, 4 domini)"
# la console contiene anche il secondo stallo (stesso lettore): solo fino alla lettura di bo_domain del primo
P1=$(mktemp)
tr -d '\r' < "$P0" | awk '/panic: deadlres_td_sleep_q/ {p=1} p {print} /^0xfffff80020c27d78:/ {exit}' > "$P1"
echo '```'
sed -n '/^panic: deadlres/,/^Stopped at/p' "$P1"
awk '/^db> show alllocks/ {p=1} p {print} p && /^Process 0 / {getline; print; exit}' "$P1"
sed -n '/^Tracing pid 8 tid 100082/,/^--- trap/p' "$P1"
sed -n '/^Tracing pid 14 tid 100090/,/^--- trap/p' "$P1"
sed -n '/^db> show bufqueues/,/^Buf domain 2/p' "$P1"
sed -n '/^db> show vnode 0xfffff80020c27c08/,/dev vtbd2/p' "$P1"
sed -n '/^db> x\/x 0xfffff80020c27d78/,$p' "$P1"
echo '```'
: >| "$P1"
echo
echo "## II.5 DDB, riproduttore (kern.nbuf=2048, un dominio, 26/11 21:09)"
echo '```'
sed -n '/^db> show bufqueues/,/Total buffers/p' "$R/ddb-stallo-r1.txt"
for t in 'Tracing command bufdaemon pid 8 tid 100082' 'Tracing command syncer pid 14' 'Tracing command cp pid 1550'; do
	awk -v t="$t" 'index($0, t) == 1 {p=1} p {print} p && /^--- / {exit}' "$R/ddb-stallo-r1.txt"
done
echo '```'
echo
echo "## II.6 Riproduttore e previsioni"
for f in $H/banco/g0/riproduci_bufspace.sh $H/banco/g0/riproduci_bufspace2.sh $H/banco/g0/sorveglia_stallo.sh $R/PREVISIONI-bufspace.txt; do
	echo
	echo "\`$f\`:"
	echo '```'
	cat "$f"
	echo '```'
done
