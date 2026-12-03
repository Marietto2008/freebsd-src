#!/bin/sh
# crash_loop.sh -- G0 5.2 «crash consistency», SULL'HOST: N giri (default 500) di
#   avvio della VM h2prova -> crash_verifica.sh (fsck completo dei due volumi, montaggio, marcatori dei 10 giri
#   precedenti intatti) -> crash_carico.sh (marcatori con fsync + rumore + bulkfree) -> attesa a caso 5-60 s ->
#   bhyvectl --destroy (vm.sh uccidi).
# Le righe «OK ...» del carico arrivano via ssh e finiscono in registri/crash-<data>/marcatori-<giro>.txt: sono i
# marcatori il cui fsync era gia' tornato prima del crash, e il giro dopo li deve ritrovare tutti.
# Si FERMA, lasciando la VM com'e', al primo fsck sporco, montaggio fallito, marcatore perso o rotto, panic sulla
# console o VM che non risponde. Per fermarlo a fine giro: touch registri/crash-<data>/FERMA.
# Uso: sh crash_loop.sh [giri] [primo-giro]   [claude 23/11/2026]
set -u
H=/mnt/linuxulator2/vm/hammer2
B=$H/banco
V=$B/ssh-vm.sh
# dal 25/11 le immagini stanno su da0p2 (UFS): il Seagate del pool linuxulator2 sotto il carico del ciclo si e'
# sospeso 5 volte la sera del 24/11 (decisione dell'utente). Le copie vecchie restano in $H/immagini.
# Dal 27/11 (#24) sull'SSD SATA ada2p2 (I=/mnt/ada2p2/hammer2-prove): il ponte USB del G-DRIVE ha restituito una
# lettura corta muta il 26/11.
I=${I:-/mnt/da0p2/Backup/vm/hammer2-immagini}
IMG=$I/ufs-HAMMER2-20261122-053725.img
DA=$I/disco-h2-g0a.img
DB=$I/disco-h2-g0b.img
N=${1:-500}
I0=${2:-1}
FIN=${FIN:-10}
OUT=${OUT:-$H/registri/crash-$(date +%Y%m%d-%H%M%S)}
mkdir -p "$OUT"
L=$OUT/giri.log
echo "registri in $OUT"

dice() { echo "$(date +%T) $*" | tee -a "$L"; }
ferma() { dice "STOP: $*"; exit 1; }

console() { ls -t $H/registri/vm-console-*.log | head -1; }

aspetta_ssh() {
	t0=$(date +%s)
	while [ $(( $(date +%s) - t0 )) -lt 300 ]; do
		timeout 15 "$V" true 2>/dev/null && { echo $(( $(date +%s) - t0 )); return 0; }
		sleep 3
	done
	return 1
}

panic_dal() {	# $1 = file console, $2 = byte di partenza
	sudo -n tail -c +$(( $2 + 1 )) "$1" | tr -d '\r' | grep -i -E -A4 'panic|fatal trap|KDB: enter|^db>' | head -16
}

# il kit nella VM deve essere QUELLO dell'host (lezione del 23/11: lunghe.sh vecchio nella VM)
copia_kit() {
	for f in crash_carico.sh crash_verifica.sh; do
		"$V" "cat > /root/g0/$f" < "$B/g0/$f" || return 1
	done
}

i=$I0
while [ $i -le $((I0 + N - 1)) ]; do
	[ -e "$OUT/FERMA" ] && { dice "FERMA trovato: fine prima del giro $i (VM lasciata accesa)"; exit 0; }
	if [ "$(sh $B/vm.sh stato)" != "h2prova spenta" ] && ! timeout 15 "$V" true 2>/dev/null; then
		ferma "giro $i: la VM esiste ma non risponde"
	fi
	# la console va misurata PRIMA dell'avvio: un panic durante il boot deve cadere nella finestra del giro
	C=$(console); C0=$(sudo -n wc -c < "$C")
	if [ "$(sh $B/vm.sh stato)" = "h2prova spenta" ]; then
		# </dev/null e 2>&1: il daemon di bhyve non deve ereditare la pipe di chi ci lancia, altrimenti chi legge
		# l'uscita (tail, il compito in sottofondo) non vede mai la fine e l'avviso di STOP non arriva (23/11 21:16)
		sh $B/vm.sh avvia "$IMG" "$DA" "$DB" </dev/null >/dev/null 2>&1 || ferma "giro $i: avvio fallito"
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
	timeout 1800 "$V" "sh /root/g0/crash_verifica.sh $i $da" < "$OUT/attesi-$i.txt" > "$OUT/verifica-$i.txt" 2>&1
	rc=$?
	tv=$(( $(date +%s) - tv ))
	riga=$(grep -E '^(FSCK|MARCATORI)' "$OUT/verifica-$i.txt" | tr '\n' ' ')
	if [ $rc != 0 ]; then
		sed 's/^/    /' "$OUT/verifica-$i.txt" | head -40 | tee -a "$L"
		ferma "giro $i: verifica rc=$rc ($riga)"
	fi
	: >| "$OUT/attesi-$i.txt"

	# carico, poi crash a caso
	"$V" "sh /root/g0/crash_carico.sh $i" > "$OUT/grezzo-$i.txt" 2>&1 &
	sp=$!
	w=$(jot -r 1 5 60)
	sleep "$w"
	sh $B/vm.sh uccidi >/dev/null
	kill $sp 2>/dev/null; wait $sp 2>/dev/null
	# bhyve esce qualche istante DOPO il destroy: il giro dopo lo trovava ancora vivo e si fermava con «esiste
	# ma non risponde» (giro 203, 23/11 15:47)
	t0=$(date +%s)
	while [ "$(sh $B/vm.sh stato)" != "h2prova spenta" ]; do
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
	fm=$(sudo -n tail -c +$(( C0 + 1 )) "$C" | tr -d '\r' | grep -E 'ERR\(0[01]\)->allocated [1-9]|00->11 critical|encountered CRC errors|bulkfree was aborted' | head -4)
	[ -n "$fm" ] && ferma "giro $i: freemap incoerente secondo il bulkfree: $fm"
	[ $tv -gt 300 ] && dice "giro $i: ATTENZIONE verifica LENTA: ${tv}s"
	dice "giro $i: ssh dopo ${s}s | verifica ${tv}s | $riga| nuovi marcatori $nm | distrutta dopo ${w}s"
	i=$((i + 1))
done
dice "FINE: $N giri senza errori"
