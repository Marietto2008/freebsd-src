#!/bin/sh
# migra_hitachi.sh -- UNA VOLTA SOLA, per un disco cifrato con la versione del 06/12 (radice HAMMER2 in GELI con -g e i
# loader di quel giorno): aggiorna i loader dentro e fuori il volume e toglie il flag -g, cosi' i loader di serie degli
# altri sistemi (quello dell'host compreso) non chiedono piu' la sua passphrase quando avviano un altro disco. I dischi
# cifrati con cifra_installazione.sh dal 07/12 sono gia' cosi' e non ne hanno bisogno.
#
#   sh migra_hitachi.sh
#
# Per scrivere nel volume servono la passphrase e HAMMER2, che l'host non ha: lo script accende la VM di appoggio con
# il disco (g4.sh lo accetta solo con il seriale dell'Hitachi), ci copia i binari del ramo appena costruiti, chiede la
# passphrase sul tuo terminale UNA volta e alla fine spegne la VM.
# DISCO, IMG, KH: per le prove (un'immagine al posto di /dev/ada2, un'altra VM di appoggio, un altro known_hosts).
# [claude 07/12/2026]
set -eu
B=/mnt/linuxulator2/vm/hammer2/banco
O=/mnt/linuxulator2/vm/hammer2/obj/mnt/linuxulator2/vm/hammer2/src/amd64.amd64
IMG=${IMG:-/mnt/linuxulator2/vm/hammer2/prove-makefs/prova-20261206-162820/ibrido.img}
DISCO=${DISCO:-/dev/ada2}
KH=${KH:-$B/known_hosts_appoggio}
MAC=58:9c:fc:00:26:01
# la VM accetta la chiave dell'utente marietto: la uso esplicitamente, anche quando lo script gira da root
CHIAVE=${CHIAVE:-/home/marietto/.ssh/id_ed25519}
[ -r "$CHIAVE" ] || { echo "non leggo la chiave ssh $CHIAVE (CHIAVE= per sceglierne un'altra)"; exit 1; }
SSHO="-i $CHIAVE -o IdentitiesOnly=yes -o UserKnownHostsFile=$KH -o StrictHostKeyChecking=accept-new -o ConnectTimeout=5"
for f in stand/i386/loader_lua/loader_lua stand/efi/loader_lua/loader_lua.efi stand/i386/gpthammer2boot/gpthammer2boot \
    sys/modules/geom/geom_eli/geom_eli.ko sbin/hammer2be/hammer2be; do
	[ -f "$O/$f" ] || { echo "manca $O/$f"; exit 1; }
	strings "$O/$f" | grep -q 'has no boot flag' || case $f in *geom_eli.ko|*hammer2be) ;; *)
		echo "$f non e' la versione che apre la radice senza -g"; exit 1 ;; esac
done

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

# i binari del ramo, in una cartella della VM
ssh -n $SSHO -o BatchMode=yes "root@$IP" 'mkdir -p /tmp/nuovi'
for f in stand/i386/loader_lua/loader_lua stand/efi/loader_lua/loader_lua.efi stand/i386/gpthammer2boot/gpthammer2boot \
    sys/modules/geom/geom_eli/geom_eli.ko sbin/hammer2be/hammer2be; do
	ssh $SSHO -o BatchMode=yes "root@$IP" "cat > /tmp/nuovi/${f##*/}" < "$O/$f"
done
ssh $SSHO -o BatchMode=yes "root@$IP" 'cat > /tmp/migra.sh' <<'FINE_REMOTO'
set -eu
D=vtbd1
case "$(cat /tmp/disco)" in /dev/ada2) diskinfo -v /dev/$D | grep -q <DISK-IDENT> || { echo "vtbd1 non e' l'Hitachi"; exit 1; } ;; esac
P=$(gpart show -p $D | awk '$4 == "dragonfly-hammer2" {print $3; exit}')
[ -n "$P" ] || { echo "nessuna partizione HAMMER2 su $D"; exit 1; }
geli dump $P >/dev/null 2>&1 || { echo "$P non e' cifrata"; exit 1; }
echo "Radice cifrata: $P. Scrivi la sua passphrase:"
[ -c /dev/$P.eli ] || geli attach $P
M=/tmp/migra-radice; mkdir -p $M
mount -t hammer2 /dev/$P.eli@ROOT $M
pfs=$(hammer2 -s $M pfs-list | awk 'NR > 1 && ($NF == "ROOT" || $NF ~ /^ROOT\./) {print $NF}')
umount $M
for f in $pfs; do
	mount -t hammer2 /dev/$P.eli@$f $M
	for x in loader loader_lua; do cat /tmp/nuovi/loader_lua > $M/boot/$x; done
	for x in loader.efi loader_lua.efi; do cat /tmp/nuovi/loader_lua.efi > $M/boot/$x; done
	cat /tmp/nuovi/gpthammer2boot > $M/boot/gpthammer2boot
	cat /tmp/nuovi/geom_eli.ko > $M/boot/kernel/geom_eli.ko
	cat /tmp/nuovi/hammer2be > $M/sbin/hammer2be
	echo "  aggiornati i loader e geom_eli in $f"
	umount $M
done
E=$(gpart show -p $D | awk '$4 == "efi" {print $3; exit}')
if [ -n "$E" ]; then
	mount -t msdosfs /dev/$E $M
	cat /tmp/nuovi/loader_lua.efi > $M/EFI/BOOT/BOOTX64.EFI
	umount $M
	echo "  aggiornato loader.efi nella ESP ($E)"
fi
I=$(gpart show $D | awk '$4 == "freebsd-boot" {print $3; exit}')
[ -z "$I" ] || { gpart bootcode -p /tmp/nuovi/gpthammer2boot -i $I $D >/dev/null; echo "  aggiornato gpthammer2boot (indice $I)"; }
sync
geli detach $P.eli
geli configure -G $P 2>/dev/null || true
geli dump $P | grep -q 'flags: 0x2[0-9a-f]\{2\}' || true
echo "  flag di $P: $(geli dump $P | awk '/flags:/ {print $2}') (senza 0x80: i loader di serie non la guardano piu')"
echo MIGRAZIONE-FINITA
FINE_REMOTO
ssh $SSHO -o BatchMode=yes "root@$IP" "echo $DISCO > /tmp/disco"
ssh $SSHO -t "root@$IP" 'sh /tmp/migra.sh'
