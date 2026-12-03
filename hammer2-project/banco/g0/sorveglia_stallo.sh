#!/bin/sh
# sorveglia_stallo.sh -- sull'HOST, mentre il riproduttore dello stallo del bufspace gira nella VM h2prova:
# ogni 10 s legge le scritture+letture su <disco> (iostat) e la CPU di bhyve; dopo <campioni> campioni di fila con
# zero I/O e CPU < 5% dichiara lo stallo, entra in DDB con la sequenza da console (CR ~ Ctrl-B,
# ALT_BREAK_TO_DEBUGGER di std.debug) e salva show bufqueues, show alllocks, ps e alltrace in <uscita>.
# Esce anche dopo <minuti> senza stallo, o quando finisce il processo <pid> (il carico).
# Uso: sh sorveglia_stallo.sh <uscita> [minuti] [disco] [campioni] [pid]
# [claude 26/11/2026]
set -u
OUT=${1:?file di uscita}
MIN=${2:-30}
DISCO=${3:-ada2}
NC=${4:-6}
PID_CARICO=${5:-}
C=$(ls -t /mnt/linuxulator2/vm/hammer2/registri/vm-console-*.log | head -1)
pid=$(pgrep -f 'bhyve(: | .* )h2prova( |$)' | head -1)
[ -n "$pid" ] || { echo "h2prova non gira"; exit 1; }
fine=$(( $(date +%s) + MIN * 60 ))
zeri=0
while [ $(date +%s) -lt $fine ]; do
	if [ -n "$PID_CARICO" ] && ! kill -0 "$PID_CARICO" 2>/dev/null; then echo "$(date +%T) carico finito, nessuno stallo"; exit 0; fi
	io=$(iostat -x -w 10 -c 2 "$DISCO" | tail -1 | awk '{print $2 + $3}')
	cpu=$(ps -o %cpu= -p "$pid" | tr -d ' ')
	if [ "${io%.*}" = 0 ] && [ "${cpu%.*}" -lt 5 ]; then zeri=$((zeri + 1)); else zeri=0; fi
	[ $zeri -ge $NC ] && break
done
if [ $zeri -lt $NC ]; then echo "$(date +%T) nessuno stallo in $MIN minuti"; exit 0; fi
echo "$(date +%T) STALLO: $NC campioni di fila senza I/O su $DISCO (bhyve cpu $cpu%)"
n0=$(sudo -n wc -c < "$C")
sudo -n sh -c "printf '\r~\002' > /dev/nmdm18B"
sleep 3
sudo -n sh -c "printf 'set \$lines = 0\r' > /dev/nmdm18B"; sleep 2
for c in 'show bufqueues' 'show alllocks' 'ps' 'alltrace'; do
	sudo -n sh -c "printf '$c\r' > /dev/nmdm18B"; sleep 8
done
sleep 10
sudo -n tail -c +$((n0 + 1)) "$C" | tr -d '\r' > "$OUT"
echo "$(date +%T) DDB salvato in $OUT ($(wc -l < "$OUT") righe)"
