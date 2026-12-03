#!/bin/sh
# copia_g0b_su_da0p2.sh -- rifa' la copia verificata del solo disco-h2-g0b.img (la prima e' rimasta a meta' alle 01:05
# del 25/11, quando la radice si e' riempita per la compilazione di codex). Stesso metodo di copia_immagini_su_da0p2.sh:
# sorgente letta una volta (sha256 sul flusso), conv=sparse, sentinella su errori USB o del pool.  [claude 25/11/2026]
set -u
S=/tmp/claude-1001/-mnt-linuxulator2-freebsd-radxa-src/5c397449-f584-4e61-9504-47b7fe6ab862/scratchpad
N0=$(wc -l < /var/log/messages)
[ -p "$S/fifo-disco-h2-g0b.img" ] || { echo "manca il fifo"; exit 1; }
: >| /mnt/da0p2/Backup/vm/hammer2-immagini/disco-h2-g0b.img
echo "$(date +%T) copio disco-h2-g0b.img"
sha256 -q < "$S/fifo-disco-h2-g0b.img" > "$S/sha-src-disco-h2-g0b.img" &
dd if=/mnt/linuxulator2/vm/hammer2/immagini/disco-h2-g0b.img bs=1m 2>/dev/null \
    | tee "$S/fifo-disco-h2-g0b.img" \
    | dd of=/mnt/da0p2/Backup/vm/hammer2-immagini/disco-h2-g0b.img bs=1m conv=sparse,notrunc 2>/dev/null &
P=$!
while kill -0 "$P" 2>/dev/null; do
	sleep 5
	if tail -n +$((N0 + 1)) /var/log/messages | grep -q -E 'CCB request completed with an error|pool I/O failure'; then
		echo "$(date +%T) SENTINELLA: errori USB o del pool, interrompo"
		pkill -f '^dd if=/mnt/linuxulator2/vm/hammer2/immagini/'
		exit 2
	fi
done
wait
hs=$(cat "$S/sha-src-disco-h2-g0b.img"); hd=$(sha256 -q /mnt/da0p2/Backup/vm/hammer2-immagini/disco-h2-g0b.img)
if [ "$hs" = "$hd" ]; then echo "$(date +%T) disco-h2-g0b.img IDENTICO ($hs)"
else echo "$(date +%T) disco-h2-g0b.img DIVERSO sorgente $hs destinazione $hd"; exit 3; fi
ls -las /mnt/da0p2/Backup/vm/hammer2-immagini
