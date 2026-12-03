#!/bin/sh
# copia_immagini_su_da0p2.sh -- copia verificata delle tre immagini della VM h2prova dal pool linuxulator2 (disco
# Seagate USB che degrada: sospeso 5 volte la sera del 24/11) a /mnt/da0p2/Backup/vm/hammer2-immagini (UFS), su
# decisione dell'utente del 25/11. Un file alla volta; la sorgente si legge UNA volta (sha256 sul flusso via fifo);
# destinazione sparsa (conv=sparse); sentinella su /var/log/messages: al primo errore USB o del pool si ferma.
# Percorsi LETTERALI nei comandi che scrivono (hook contro le variabili vuote).   [claude 25/11/2026]
set -u
S=/tmp/claude-1001/-mnt-linuxulator2-freebsd-radxa-src/5c397449-f584-4e61-9504-47b7fe6ab862/scratchpad
N0=$(wc -l < /var/log/messages)

sentinella() {	# $1 = pid della pipeline da sorvegliare
	while kill -0 "$1" 2>/dev/null; do
		sleep 5
		if tail -n +$((N0 + 1)) /var/log/messages | grep -q -E 'CCB request completed with an error|pool I/O failure'; then
			echo "$(date +%T) SENTINELLA: errori USB o del pool, interrompo"
			pkill -f '^dd if=/mnt/linuxulator2/vm/hammer2/immagini/'
			exit 2
		fi
	done
}

verifica() {	# $1 = nome del file
	wait
	hs=$(cat "$S/sha-src-$1"); hd=$(sha256 -q "/mnt/da0p2/Backup/vm/hammer2-immagini/$1")
	if [ "$hs" = "$hd" ]; then echo "$(date +%T) $1 OK sha256 $hs"
	else echo "$(date +%T) $1 SHA256 DIVERSO sorgente $hs destinazione $hd"; exit 3; fi
}

for f in ufs-HAMMER2-20261122-053725.img disco-h2-g0a.img disco-h2-g0b.img; do
	[ -e "/mnt/da0p2/Backup/vm/hammer2-immagini/$f" ] && { echo "ESISTE GIA' $f: non sovrascrivo"; exit 1; }
	[ -p "$S/fifo-$f" ] || mkfifo "$S/fifo-$f"
done

echo "$(date +%T) copio ufs-HAMMER2-20261122-053725.img"
sha256 -q < "$S/fifo-ufs-HAMMER2-20261122-053725.img" > "$S/sha-src-ufs-HAMMER2-20261122-053725.img" &
dd if=/mnt/linuxulator2/vm/hammer2/immagini/ufs-HAMMER2-20261122-053725.img bs=1m 2>/dev/null \
    | tee "$S/fifo-ufs-HAMMER2-20261122-053725.img" \
    | dd of=/mnt/da0p2/Backup/vm/hammer2-immagini/ufs-HAMMER2-20261122-053725.img bs=1m conv=sparse 2>/dev/null &
sentinella $!
verifica ufs-HAMMER2-20261122-053725.img

echo "$(date +%T) copio disco-h2-g0a.img"
sha256 -q < "$S/fifo-disco-h2-g0a.img" > "$S/sha-src-disco-h2-g0a.img" &
dd if=/mnt/linuxulator2/vm/hammer2/immagini/disco-h2-g0a.img bs=1m 2>/dev/null \
    | tee "$S/fifo-disco-h2-g0a.img" \
    | dd of=/mnt/da0p2/Backup/vm/hammer2-immagini/disco-h2-g0a.img bs=1m conv=sparse 2>/dev/null &
sentinella $!
verifica disco-h2-g0a.img

echo "$(date +%T) copio disco-h2-g0b.img"
sha256 -q < "$S/fifo-disco-h2-g0b.img" > "$S/sha-src-disco-h2-g0b.img" &
dd if=/mnt/linuxulator2/vm/hammer2/immagini/disco-h2-g0b.img bs=1m 2>/dev/null \
    | tee "$S/fifo-disco-h2-g0b.img" \
    | dd of=/mnt/da0p2/Backup/vm/hammer2-immagini/disco-h2-g0b.img bs=1m conv=sparse 2>/dev/null &
sentinella $!
verifica disco-h2-g0b.img

echo "$(date +%T) FINE: tre immagini copiate e verificate"
ls -las /mnt/da0p2/Backup/vm/hammer2-immagini
