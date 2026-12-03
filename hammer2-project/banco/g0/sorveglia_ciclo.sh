#!/bin/sh
# sorveglia_ciclo.sh -- sull'host: sorveglia crash_loop.sh ed ESCE (richiamando chi l'ha lanciato) quando:
#   - il ciclo e' fermo (riga «FERMA» o «STOP» o «ferma» in giri.log, o FERMA trovato), o una riga ATTENZIONE nuova;
#   - panic/trappola/debugger nella console dopo l'avvio del sorvegliante;
#   - nessuna riga nuova in giri.log da 15 minuti (ciclo bloccato);
#   - sono passati <ogni> giri (controllo periodico).
# Uso: sh sorveglia_ciclo.sh <cartella-del-ciclo> [ogni]   [claude 25/11/2026]
set -u
H=/mnt/linuxulator2/vm/hammer2
D=${1:?cartella del ciclo}
OGNI=${2:-10}
L=$D/giri.log
# il lettore della console puo' essere rimasto quello di un avvio precedente: si guarda il registro piu' grande
# fra quelli scritti di recente
# CONS: per il ciclo di G1 la console di h2radice (g1-console-*.log, di root: letta con sudo -n)
CONS=${CONS:-$(ls -t $H/registri/vm-console-*.log | head -3 | xargs ls -S | head -1)}
lc() { if [ -r "$CONS" ]; then "$@"; else sudo -n "$@"; fi; }
C0=$(lc wc -c "$CONS" | awk '{print $1}')
n0=$(cat "$L" 2>/dev/null | grep -c ' giro [0-9]*: ssh dopo')
r0=$(cat "$L" 2>/dev/null | wc -l)
t_ultima=$(date +%s)
while :; do
	sleep 30
	if lc tail -c +$((C0 + 1)) "$CONS" | tr -d '\r' | grep -q -i -E 'panic:|fatal trap|KDB: enter|^db>'; then
		echo "$(date +%T) CONSOLE: panic o debugger"
		lc tail -c +$((C0 + 1)) "$CONS" | tr -d '\r' | grep -i -E -A3 'panic:|fatal trap' | head -12
		exit 1
	fi
	r=$(cat "$L" 2>/dev/null | wc -l)
	if [ "$r" -gt "$r0" ]; then
		nuove=$(tail -n $((r - r0)) "$L")
		r0=$r; t_ultima=$(date +%s)
		if echo "$nuove" | grep -q -E 'FERMA|STOP|ferma|ATTENZIONE'; then
			echo "$(date +%T) riga da guardare:"; echo "$nuove" | tail -5; exit 1
		fi
	fi
	n=$(cat "$L" 2>/dev/null | grep -c ' giro [0-9]*: ssh dopo')
	if [ $((n - n0)) -ge "$OGNI" ]; then
		echo "$(date +%T) $((n - n0)) giri nuovi (totale $n):"; tail -3 "$L"; exit 0
	fi
	if [ $(( $(date +%s) - t_ultima )) -ge 900 ]; then
		echo "$(date +%T) nessuna riga nuova in giri.log da 15 minuti"; tail -3 "$L"; exit 1
	fi
done
