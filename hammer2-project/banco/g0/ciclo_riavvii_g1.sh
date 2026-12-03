#!/bin/sh
# ciclo_riavvii_g1.sh N -- G1b: N cicli di riavvio della VM h2radice (radice HAMMER2). Ogni giro: shutdown -r
# dall'ospite, bhyve esce, la VM riparte con g1.sh, si aspetta ssh, si controlla che / sia /dev/vtbd0p1@ROOT in
# scrittura (e ci si scrive), e che la console non abbia panic. Si ferma al primo problema, lasciando la VM com'e'.
# Registro: registri/g1-riavvii-<data>/giri.log.  Variabili: IMG, BOOT.
set -u
H=/mnt/linuxulator2/vm/hammer2; B=$H/banco
N=${1:?numero di cicli}
IMG=${IMG:-/mnt/ada2p2/hammer2-prove/radice-h2-g1.img}
BOOT=${BOOT:-$H/immagini/h2radice-20261129-190036/boot-h}
RADICE=${RADICE:-/dev/vtbd0p1@ROOT}	# G2: la radice montata dal nome /dev/hammer2id/<fsid>@ROOT
OUT=$H/registri/g1-riavvii-$(date +%Y%m%d-%H%M%S); mkdir -p "$OUT"; G=$OUT/giri.log
S=$B/ssh-g1.sh
dice() { echo "$(date +%T) $*" | tee -a "$G"; }
ferma() { dice "STOP: $*"; exit 1; }
console() { echo "$H/registri/$(sudo -n ls -t $H/registri/ | grep '^g1-console-' | head -1)"; }
pid_bhyve() { pgrep -f 'bhyve(: | .* )h2radice( |$)' | head -1; }
aspetta_ssh() { t=$(date +%s); until sh $S true </dev/null 2>/dev/null; do [ $(( $(date +%s) - t )) -lt 600 ] || return 1; sleep 5; done; echo $(( $(date +%s) - t )); }
[ -n "$(pid_bhyve)" ] || ferma "h2radice non gira: avviarla con g1.sh prima"
aspetta_ssh > /dev/null || ferma "niente ssh prima di cominciare"
i=1
while [ $i -le "$N" ]; do
	C=$(console); C0=$(sudo -n wc -c "$C" | awk '{print $1}')
	sh $S 'sync; shutdown -r now' </dev/null > /dev/null 2>&1
	t=$(date +%s); while [ -n "$(pid_bhyve)" ] && [ $(( $(date +%s) - t )) -lt 300 ]; do sleep 2; done
	[ -z "$(pid_bhyve)" ] || ferma "giro $i: bhyve non esce dopo shutdown -r (300 s)"
	spento=$(( $(date +%s) - t ))
	sh $B/g1.sh uccidi > /dev/null; sh $B/g1.sh avvia "$IMG" "$BOOT" > /dev/null || ferma "giro $i: avvio fallito"
	s=$(aspetta_ssh) || { p=$(sudo -n tail -c +$((C0 + 1)) "$C" | tr -d '\r' | grep -a -m3 -E 'panic|Enter full pathname|mountroot>|db>'); ferma "giro $i: niente ssh in 600 s. ${p:+console: $p}"; }
	r=$(sh $S "mount -p | awk '\$2 == \"/\" {print \$1, \$3, \$4}'; date > /g1-riavvio-$i && echo scritto" </dev/null 2>&1 | tr '\n' ' ')
	case "$r" in "$RADICE hammer2 rw scritto "*) ;; *) ferma "giro $i: radice inattesa [$r]" ;; esac
	p=$(sudo -n tail -c +$((C0 + 1)) "$C" | tr -d '\r' | grep -a -m3 -E 'panic|KDB: enter|^db>|Enter full pathname|mountroot>|lock order reversal')
	[ -z "$p" ] || ferma "giro $i: console: $p"
	dice "giro $i: spenta in ${spento}s, ssh dopo ${s}s | / = $r"
	i=$((i + 1))
done
dice "FINE: $N cicli di riavvio senza errori"
