#!/bin/sh
# sorveglia.sh -- sull'host: sorveglia le prove lunghe di G0 e ESCE (richiamando chi l'ha lanciato) al primo problema:
# panic/trappola/debugger sulla console, VM che non risponde, fsx o il ciclo bulkfree spariti, fsx che finisce
# (FINE nel suo registro: a 24 ore, o prima per un errore). Uso: sh sorveglia.sh <registro-fsx-nella-VM>
set -u
H=/mnt/linuxulator2/vm/hammer2
V=$H/banco/ssh-vm.sh
FSXLOG=${1:?registro fsx nella VM}
CONS=$(ls -t $H/registri/vm-console-*.log | head -1)
INIZIO=$(sudo -n wc -c < "$CONS")
silenzi=0
senza_fsx=0
senza_bf=0
while :; do
	sleep 60
	if sudo -n tail -c +$((INIZIO + 1)) "$CONS" | tr -d '\r' | grep -q -i -E 'panic|fatal trap|KDB: enter|^db>'; then
		echo "$(date +%T) CONSOLE: panic o debugger"
		sudo -n tail -c +$((INIZIO + 1)) "$CONS" | tr -d '\r' | grep -i -E -A3 'panic|fatal trap' | head -12
		exit 1
	fi
	stato=$(timeout 30 "$V" "pgrep -f 'fsx -q' >/dev/null && echo fsx; pgrep -f 'sleep [0-9]+; done' >/dev/null && echo bulkfree; grep -h FINE $FSXLOG 2>/dev/null" 2>/dev/null)
	if [ -z "$stato" ]; then
		silenzi=$((silenzi + 1))
		[ $silenzi -ge 5 ] && { echo "$(date +%T) la VM non risponde da 5 minuti"; exit 1; }
		continue
	fi
	silenzi=0
	case "$stato" in *FINE*) echo "$(date +%T) fsx finito: $(echo "$stato" | grep FINE)"; exit 0 ;; esac
	# un processo assente deve mancare a TRE controlli di fila: il 22/11 alle 15:43 un solo campione mancato
	# (VM a carico 29) ha fermato il sorvegliante con fsx e bulkfree vivi e vegeti.  [claude]
	case "$stato" in *fsx*) senza_fsx=0 ;; *) senza_fsx=$((senza_fsx + 1)) ;; esac
	case "$stato" in *bulkfree*) senza_bf=0 ;; *) senza_bf=$((senza_bf + 1)) ;; esac
	[ $senza_fsx -ge 3 ] && { echo "$(date +%T) fsx non c'e' piu' (3 controlli di fila)"; exit 1; }
	[ $senza_bf -ge 3 ] && { echo "$(date +%T) il ciclo bulkfree non c'e' piu' (3 controlli di fila)"; exit 1; }
done
