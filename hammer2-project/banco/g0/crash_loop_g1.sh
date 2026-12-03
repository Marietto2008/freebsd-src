#!/bin/sh
# crash_loop_g1.sh -- G1e, SULL'HOST: il ciclo dei crash di G0 con la RADICE su HAMMER2 (VM h2radice, g1.sh).
# Ogni giro: avvio (fsck(8) controlla / al boot: con errori la VM resta in utente singolo e non arriva a ssh) ->
# crash_verifica_g1.sh (radice /dev/vtbd0p1@ROOT rw, marcatori dei 10 giri precedenti intatti) -> crash_carico_g1.sh
# (marcatori con fsync sulla radice + rumore + bulkfree di /) -> attesa a caso 5-60 s -> bhyvectl --destroy.
# Derivato da crash_loop.sh (G0); si ferma al primo problema. FERMA in OUT per fermarlo a fine giro.
# Uso: sh crash_loop_g1.sh [giri] [primo-giro]
set -u
H=/mnt/linuxulator2/vm/hammer2
B=$H/banco
V=$B/ssh-g1.sh
IMG=${IMG:-/mnt/ada2p2/hammer2-prove/radice-h2-g1.img}
BOOT=${BOOT:-$H/immagini/h2radice-20261129-190036/boot-h}
N=${1:-500}
I0=${2:-1}
FIN=${FIN:-10}
OUT=${OUT:-$H/registri/crash-g1-$(date +%Y%m%d-%H%M%S)}
mkdir -p "$OUT"
L=$OUT/giri.log
echo "registri in $OUT"

dice() { echo "$(date +%T) $*" | tee -a "$L"; }
ferma() { dice "STOP: $*"; exit 1; }

console() { echo "$H/registri/$(sudo -n ls -t $H/registri/ | grep '^g1-console-' | head -1)"; }

aspetta_ssh() {
	t0=$(date +%s)
	while [ $(( $(date +%s) - t0 )) -lt 300 ]; do
		timeout 15 sh "$V" true </dev/null 2>/dev/null && { echo $(( $(date +%s) - t0 )); return 0; }
		sleep 3
	done
	return 1
}

panic_dal() {	# $1 = file console, $2 = byte di partenza
	sudo -n tail -c +$(( $2 + 1 )) "$1" | tr -d '\r' | grep -a -i -E -A4 'panic|fatal trap|KDB: enter|^db>|Enter full pathname|mountroot>|UNEXPECTED INCONSISTENCY|help!' | head -16
}

# il kit nella VM deve essere QUELLO dell'host (lezione del 23/11: lunghe.sh vecchio nella VM)
copia_kit() {
	sh "$V" 'mkdir -p /root/g0' </dev/null || return 1
	for f in crash_carico_g1.sh crash_verifica_g1.sh; do
		sh "$V" "cat > /root/g0/$f" < "$B/g0/$f" || return 1
	done
}

i=$I0
while [ $i -le $((I0 + N - 1)) ]; do
	[ -e "$OUT/FERMA" ] && { dice "FERMA trovato: fine prima del giro $i (VM lasciata accesa)"; exit 0; }
	if [ "$(sh $B/g1.sh stato)" != "h2radice spenta" ] && ! timeout 15 sh "$V" true </dev/null 2>/dev/null; then
		ferma "giro $i: la VM esiste ma non risponde"
	fi
	# la console va misurata PRIMA dell'avvio: un panic durante il boot deve cadere nella finestra del giro
	C=$(console); C0=$(sudo -n wc -c "$C" | awk '{print $1}')
	if [ "$(sh $B/g1.sh stato)" = "h2radice spenta" ]; then
		sh $B/g1.sh avvia "$IMG" "$BOOT" </dev/null >/dev/null 2>&1 || ferma "giro $i: avvio fallito"
	fi
	[ "$(console)" != "$C" ] && { C=$(console); C0=0; }
	s=$(aspetta_ssh) || { p=$(panic_dal "$C" "$C0"); ferma "giro $i: niente ssh in 300 s. ${p:+console: $p}"; }
	copia_kit || ferma "giro $i: copia del kit fallita"

	# marcatori dei FIN giri precedenti
	da=$(( i - FIN )); [ $da -lt 1 ] && da=1
	j=$da; : >| "$OUT/attesi-$i.txt"
	while [ $j -lt $i ]; do
		[ -f "$OUT/marcatori-$j.txt" ] && cat "$OUT/marcatori-$j.txt" >> "$OUT/attesi-$i.txt"
		j=$((j + 1))
	done
	# 30 minuti: il 23/11 alle 21:03-21:17 un fsck da <60 s ne ha impiegati ~14 (I/O dell'host rallentato mentre
	# partiva un'altra VM con la RTX), e la scadenza da 15 ha fermato la prova senza alcun errore di HAMMER2
	tv=$(date +%s)
	timeout 1800 sh "$V" "sh /root/g0/crash_verifica_g1.sh $i $da" < "$OUT/attesi-$i.txt" > "$OUT/verifica-$i.txt" 2>&1
	rc=$?
	tv=$(( $(date +%s) - tv ))
	riga=$(grep -E '^(RADICE|MARCATORI)' "$OUT/verifica-$i.txt" | tr '\n' ' ')
	if [ $rc != 0 ]; then
		sed 's/^/    /' "$OUT/verifica-$i.txt" | head -40 | tee -a "$L"
		ferma "giro $i: verifica rc=$rc ($riga)"
	fi
	: >| "$OUT/attesi-$i.txt"

	# carico, poi crash a caso
	sh "$V" "sh /root/g0/crash_carico_g1.sh $i" < /dev/null > "$OUT/grezzo-$i.txt" 2>&1 &
	sp=$!
	w=$(jot -r 1 5 60)
	sleep "$w"
	sh $B/g1.sh uccidi >/dev/null
	kill $sp 2>/dev/null; wait $sp 2>/dev/null
	# bhyve esce qualche istante DOPO il destroy: il giro dopo lo trovava ancora vivo e si fermava con «esiste
	# ma non risponde» (giro 203, 23/11 15:47)
	t0=$(date +%s)
	while [ "$(sh $B/g1.sh stato)" != "h2radice spenta" ]; do
		[ $(( $(date +%s) - t0 )) -lt 60 ] || ferma "giro $i: dopo il destroy bhyve e' ancora vivo da 60 s"
		sleep 1
	done
	# solo righe intere: una riga troncata dal crash non ha «fine» in coda
	grep -E '^OK [^ ]+ [0-9]+ [0-9a-f]{64} fine$' "$OUT/grezzo-$i.txt" > "$OUT/marcatori-$i.txt"
	nm=$(wc -l < "$OUT/marcatori-$i.txt" | tr -d ' ')
	altro=$(grep -v -E '^OK ' "$OUT/grezzo-$i.txt" | grep -v -E '^(Connection|Timeout|client_loop)' | head -3)
	[ -n "$altro" ] && dice "giro $i: uscita inattesa del carico: $altro"
	[ "$nm" -gt 0 ] || dice "giro $i: ATTENZIONE nessun marcatore confermato"
	: >| "$OUT/grezzo-$i.txt"

	p=$(panic_dal "$C" "$C0")
	[ -n "$p" ] && ferma "giro $i: panic sulla console: $p"
	# parere di Opus 24/11 (D7): il bulkfree del carico e' il rilevatore canonico di «allocato nella topologia ma
	# libero nella freemap». ERR(00)->allocated si stampa a ogni passata: conta solo se diverso da 0.
	fm=$(sudo -n tail -c +$(( C0 + 1 )) "$C" | tr -d '\r' | grep -a -E 'ERR\(0[01]\)->allocated [1-9]|00->11 critical|encountered CRC errors|bulkfree was aborted' | head -4)
	[ -n "$fm" ] && ferma "giro $i: freemap incoerente secondo il bulkfree: $fm"
	[ $tv -gt 300 ] && dice "giro $i: ATTENZIONE verifica LENTA: ${tv}s"
	dice "giro $i: ssh dopo ${s}s | verifica ${tv}s | $riga| nuovi marcatori $nm | distrutta dopo ${w}s"
	i=$((i + 1))
done
dice "FINE: $N giri senza errori"
