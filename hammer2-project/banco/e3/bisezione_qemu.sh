#!/bin/sh
# bisezione_qemu.sh -- per «git bisect run» nel worktree del fork di QEMU (prove/qemu-fork-base): compila
# qemu-system-x86_64 nella cartella build e fa girare in TCG il settore di prova (banco/e3/settore/disco0.img,
# int 15/86 in ciclo). Esce 0 se in 45 s scrive almeno 30 punti (buono), 1 se meno di 5 (cattivo), 125 se la
# compilazione fallisce o l'esito e' a meta' (salta). Registro: registri/estensioni-20261206/bisezione.txt
# [claude 06/12/2026]
W=/mnt/linuxulator2/vm/hammer2/prove/qemu-fork-base
R=/mnt/linuxulator2/vm/hammer2/registri/estensioni-20261206
ST=/mnt/linuxulator2/vm/wsl2/fbsd/stage/20261205-214658
D=/mnt/linuxulator2/vm/hammer2/banco/e3/settore/disco0.img
c=$(git -C $W rev-parse --short HEAD)
if ! nice -n 10 gmake -C $W/build -j10 qemu-system-x86_64 > $R/bisezione-build-$c.log 2>&1; then
	echo "$c: compilazione fallita -> salta" >> $R/bisezione.txt; exit 125
fi
L=$R/bisezione-$c.log; : > $L
timeout 45 $W/build/qemu-system-x86_64 -L $ST/share/qemu -accel tcg -machine pc -m 512 -nic none -display none \
	-drive file=$D,format=raw,if=ide -serial file:$L -monitor none < /dev/null > /dev/null 2>&1
n=$(LC_ALL=C tr -cd '.' < $L | wc -c | tr -d ' ')
if [ "$n" -ge 30 ]; then e=0; s=buono; elif [ "$n" -lt 5 ]; then e=1; s=cattivo; else e=125; s=incerto; fi
echo "$c: $n punti -> $s ($(git -C $W log -1 --format='%cs %s' | cut -c1-80))" >> $R/bisezione.txt
exit $e
