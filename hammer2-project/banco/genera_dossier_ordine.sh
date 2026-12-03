#!/bin/sh
# genera_dossier_ordine.sh -- Parte II del dossier «ordine I/O» (25/11/2026): estratti numerati dei sorgenti, script,
# uscite grezze. Scrive su stdout. Uso: sh genera_dossier_ordine.sh > file   [claude 25/11/2026]
set -u
H=/mnt/linuxulator2/vm/hammer2
S=$H/src/sys/fs/hammer2
K=$H/src/sys/kern
D=/tmp/claude-1001/-mnt-linuxulator2-freebsd-radxa-src/5c397449-f584-4e61-9504-47b7fe6ab862/scratchpad
R13=$H/registri/crash-g0-500-k13-20261125
R14=$H/registri/crash-g0-500-k14-20261125

# funzione <file> <nome>: la funzione C dal nome fino alla graffa di chiusura in colonna 1, con numeri di riga
funzione() {
	echo; echo "### $(basename "$1"): $2()"; echo '```c'
	awk -v f="$2" '
		$0 ~ "^"f"\\(" { inizio = NR; stampa = 1; if (prec != "") printf("%5d  %s\n", NR - 1, prec) }
		stampa { printf("%5d  %s\n", NR, $0) }
		stampa && /^}/ { exit }
		{ prec = $0 }' "$1"
	echo '```'
}
righe() {	# righe <file> <da> <a> <titolo>
	echo; echo "### $(basename "$1"): righe $2-$3 ($4)"; echo '```c'
	awk -v a="$2" -v b="$3" 'NR >= a && NR <= b { printf("%5d  %s\n", NR, $0) }' "$1"
	echo '```'
}
file_intero() {	# file_intero <file> <linguaggio>
	echo; echo "### $1"; echo '```'"$2"; cat "$1"; echo '```'
}

echo; echo '---'; echo; echo '# PARTE II — Sorgenti, script, uscite (generata da banco/genera_dossier_ordine.sh)'
echo; echo '## II.1 Commit del 24-25/11 (messaggi completi)'; echo '```'
git -C $H/src log -6 --format='commit %h%n%n%B' | sed 's/^Co-Authored-By:.*//'
echo '```'

echo; echo '## II.2 Il nostro albero (HEAD 284ad9467): strato I/O'
for f in hammer2_io_getblk hammer2_io_putblk hammer2_io_setflags hammer2_io_setdirty hammer2_io_bdwrite; do
	funzione $S/hammer2_io.c $f
done
c=$(grep -n 'Perform the copy-on-write operation' $S/hammer2_chain.c | head -1 | cut -d: -f1)
righe $S/hammer2_chain.c $((c - 30)) $((c + 80)) "hammer2_chain_modify: COW e setdirty"
c=$(grep -n 'Buffer I/O will be cleaned up when the volume' $S/hammer2_flush.c | head -1 | cut -d: -f1)
righe $S/hammer2_flush.c $((c - 30)) $((c + 50)) "hammer2_flush_core: setcheck per tipo"
c=$(grep -n "We can't safely flush the volume header" $S/hammer2_flush.c | head -1 | cut -d: -f1)
[ -n "$c" ] || c=$(grep -n 'VOP_FSYNC(devvp' $S/hammer2_flush.c | head -1 | cut -d: -f1)
righe $S/hammer2_flush.c $((c - 70)) $((c + 75)) "flush del dispositivo: fchain, vchain, VOP_FSYNC, intestazione"
funzione $K/vfs_vnops.c vn_fsync_buf

echo; echo '## II.3 DragonFly master (sys/vfs/hammer2, scaricato il 25/11)'
righe $D/dfly_hammer2_io.c 170 360 "_hammer2_io_getblk"
righe $D/dfly_hammer2_io.c 380 545 "_hammer2_io_putblk"
c=$(grep -n 'Buffer I/O will be cleaned up when the volume' $D/dfly_hammer2_flush.c | head -1 | cut -d: -f1)
righe $D/dfly_hammer2_flush.c $((c - 20)) $((c + 35)) "flush_core: setcheck"
righe $D/dfly_hammer2_flush.c 1420 1500 "flush del dispositivo"

echo; echo '## II.4 Script DTrace'
file_intero $H/banco/g0/misura_ordine3.sh sh
file_intero $H/banco/g0/misura_dirty2.sh sh

echo; echo '## II.5 Previsioni ed esiti (testi integrali)'
file_intero $R14/PREVISIONI-ordine.txt ''
file_intero $R13/PREVISIONI-dirty.txt ''
echo; echo '### Righe TARDI3 con ritardo > 0 (registro completo: registri/crash-g0-500-k14-20261125/ordine3-k14.dtrace.txt)'
echo '```'; grep '^TARDI3 ' $R14/ordine3-k14.dtrace.txt | awk '$8 - $6 > 0'; echo '```'
echo; echo '### Prime 20 righe TARDI3 con ritardo 0'; echo '```'
grep '^TARDI3 ' $R14/ordine3-k14.dtrace.txt | awk '$8 - $6 == 0' | head -20; echo '```'

echo; echo '## II.6 Analisi dei giri'
file_intero $R13/ANALISI-giro-3012.md markdown
echo; echo '### Giro 4047: blockref nelle 4 versioni (blockref_tid.py sui blocchi estratti dalla copia di prova)'
echo '```'; (cd $D/g4047 && python3 $H/banco/g0/blockref_tid.py blk-2c0b4000.bin blk-2c230000.bin blk-2c358000.bin \
	blk-2c484000.bin blk-2c360000.bin); echo '```'
echo; echo '### Giro 4047: l indiretto 8c00000000000000/58 della directory 0xa70366 nelle 4 zone (hammer2 show)'
echo '```'
F=$R14/show-4047-vtbd1.txt
for m in $(grep -n -E 'inode\.[0-9]+ +[0-9a-f]+ 0000000000a70366/0' $F | cut -d: -f1); do
	z=$(awk -v n=$m '/^volume\.[0-3] /{v=$1} NR==n{print v; exit}' $F)
	k=$(awk -v n=$m 'NR>n && / 8c00000000000000\/58/{print NR; exit}' $F)
	echo "$z: $(sed -n "${k}p;$((k+1))p;$((k+3))p" $F | tr -s ' ' | tr '\n' ' ')"
done
echo '```'
file_intero $H/banco/g0/blockref_tid.py python
