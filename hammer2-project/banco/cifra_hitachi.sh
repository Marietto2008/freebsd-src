#!/bin/sh
# cifra_hitachi.sh -- UN comando, dall'host: cifra con GELI, sul posto, l'installazione HAMMER2 che c'e' sull'Hitachi.
#
#   sh cifra_hitachi.sh
#
# Di solito NON serve: dal 07/12 il loader carica geom_eli da solo, e cifra_installazione.sh gira direttamente su
# qualunque FreeBSD (sudo sh cifra_installazione.sh). Serve solo se il disco ha ancora loader precedenti al 07/12,
# che vogliono geom_eli_load in loader.conf, e il sistema che cifra non sa scrivere in HAMMER2.
# Il kernel dell'host non ha HAMMER2, quindi lo script accende da solo la VM di appoggio con l'Hitachi come secondo
# disco (g4.sh lo accetta solo con il seriale dell'Hitachi), ci lancia cifra_installazione.sh su quel disco (sul tuo
# terminale compaiono solo la conferma, la passphrase e l'avanzamento) e alla fine spegne la VM.
# IMG: immagine della VM di appoggio (default: il disco ibrido delle prove del 06/12, con i binari nuovi).
# DISCO: per le prove, un'immagine al posto dell'Hitachi (default /dev/ada2).
# [claude 06/12/2026]
set -eu
B=/mnt/linuxulator2/vm/hammer2/banco
IMG=${IMG:-/mnt/linuxulator2/vm/hammer2/prove-makefs/prova-20261206-162820/ibrido.img}
DISCO=${DISCO:-/dev/ada2}
MAC=58:9c:fc:00:26:01
KH=${KH:-$B/known_hosts_appoggio}
# la VM accetta la chiave dell'utente marietto: la uso esplicitamente, anche quando lo script gira da root
CHIAVE=${CHIAVE:-/home/marietto/.ssh/id_ed25519}
[ -r "$CHIAVE" ] || { echo "non leggo la chiave ssh $CHIAVE (CHIAVE= per sceglierne un'altra)"; exit 1; }
SSHO="-i $CHIAVE -o IdentitiesOnly=yes -o UserKnownHostsFile=$KH -o StrictHostKeyChecking=accept-new -o ConnectTimeout=5"

sh "$B/g4.sh" stato | grep -q spenta || { echo "la VM h2uefi e' gia' accesa: spegnila prima (sh $B/g4.sh spegni)"; exit 1; }
echo "Accendo la VM di appoggio con $DISCO..."
DISCO2=$DISCO sh "$B/g4.sh" avvia "$IMG" >/dev/null
spegni() {
	echo "Spengo la VM..."
	[ -n "${IP:-}" ] && ssh -n $SSHO -o BatchMode=yes "root@$IP" 'shutdown -p now' >/dev/null 2>&1 || true
	i=0; while sh "$B/g4.sh" stato | grep -q gira && [ $i -lt 40 ]; do sleep 3; i=$((i + 1)); done
	sh "$B/g4.sh" spegni >/dev/null 2>&1 || true
}
trap spegni EXIT

# l'indirizzo della VM (DHCP, il suo MAC e' fisso): la tabella ARP, l'ultimo indirizzo usato, e se non basta un
# ping a tutta la rete locale, che riempie la tabella ARP; finche' ssh non risponde
ULTIMO=$B/.ip-appoggio
rete=$(ifconfig | awk '/inet / && $2 !~ /^127\./ {split($2, a, "."); print a[1] "." a[2] "." a[3]; exit}')
IP=""; i=0
while [ -z "$IP" ] && [ $i -lt 40 ]; do
	sleep 5; i=$((i + 1))
	c=$(arp -an | awk -v m="$MAC" '$4 == m {gsub(/[()]/, "", $2); print $2; exit}')
	[ -n "$c" ] || c=$(cat "$ULTIMO" 2>/dev/null || true)
	if [ -n "$c" ] && ssh -n $SSHO -o BatchMode=yes "root@$c" true 2>/dev/null; then IP=$c; break; fi
	if [ $((i % 6)) = 0 ] && [ -n "$rete" ]; then
		n=1; while [ $n -lt 255 ]; do ping -c 1 -t 1 "$rete.$n" >/dev/null 2>&1 & n=$((n + 1)); done; wait
	fi
done
[ -n "$IP" ] || { echo "la VM non risponde su ssh${c:+ ($c)}: ultimo errore:"; [ -n "${c:-}" ] && ssh -n $SSHO -o BatchMode=yes "root@$c" true 2>&1 | tail -2; exit 1; }
echo "$IP" >| "$ULTIMO"

ssh $SSHO -o BatchMode=yes "root@$IP" 'cat > /root/cifra_installazione.sh' < "$B/cifra_installazione.sh"
# vtbd1 = l'Hitachi (g4.sh ha controllato il seriale; la VM lo vede con lo stesso seriale)
if [ "$DISCO" = /dev/ada2 ]; then
	ssh $SSHO -t "root@$IP" 'diskinfo -v /dev/vtbd1 | grep -q <DISK-IDENT> && sh /root/cifra_installazione.sh vtbd1'
else
	ssh $SSHO -t "root@$IP" 'sh /root/cifra_installazione.sh vtbd1'
fi
