#!/bin/sh
# crash_carico_g1.sh GIRO -- G1e, DENTRO la VM h2radice (radice HAMMER2): il carico di un giro del ciclo dei crash.
# Come crash_carico.sh di G0, ma tutto sulla RADICE: marcatori in /var/crash-g1/it<giro>/ con la riga
#     OK <percorso> <byte> <sha256> fine
# stampata SOLO DOPO file temporaneo -> fsync -> rename -> fsync della cartella; rumore senza fsync: un albero copiato
# e cancellato in /var/rumore-g1 e bulkfree della radice a ciclo (l'immagine non ha fsx). Lo ferma la distruzione.
set -u
GIRO=${1:?giro}
D=/var/crash-g1/it$GIRO
mkdir -p "$D" /var/rumore-g1
fsync /var/crash-g1 "$D"
daemon -o /dev/null /bin/sh -c 'while :; do cp -R /usr/share/man /var/rumore-g1/m; rm -rf /var/rumore-g1/m; done'
daemon -o /dev/null /bin/sh -c 'while :; do hammer2 bulkfree /; sleep 5; done'
k=0
while :; do
	k=$((k + 1))
	n=$(jot -r 1 1 262144)
	t="$D/.tmp$k"
	f="$D/m$k"
	if [ $((k % 2)) = 0 ]; then
		dd if=/dev/random of="$t" bs="$n" count=1 2>/dev/null
	else
		yes "hammer2 radice crash giro $GIRO marcatore $k" | head -c "$n" > "$t"
	fi
	h=$(sha256 -q "$t")
	fsync "$t"
	mv "$t" "$f"
	fsync "$D"
	echo "OK $f $n $h fine"
	sleep 0.1
done
