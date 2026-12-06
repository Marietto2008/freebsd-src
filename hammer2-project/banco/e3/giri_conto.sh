#!/bin/sh
# giri_conto.sh N [etichetta] -- E3: avvia N volte il disco di riferimento in QEMU (tcg, senza rete) e dice per ogni
# giro se il loader arriva a «Loading kernel» (SUPERA) entro 240 s; altrimenti FERMO con CS:EIP, ultima voce del
# conto alla rovescia e byte della console. Il registro di ogni giro e' quello stampato da qemu_bios.sh.
# [claude 06/12/2026; 06/12 ore 11: registro preso dall'uscita di qemu_bios.sh, non da ls -t]
H=/mnt/linuxulator2/vm/hammer2
Q=$H/banco/e3/qemu_bios.sh
D=${DISCO:-$H/prove/fbsd151-ufs-rif.raw}
reg() { printf 'info registers\n' | nc -N -w 1 127.0.0.1 4561 2>/dev/null | LC_ALL=C tr -cd '\12\40-\176' | /usr/bin/grep -E '^(EIP|CS )' | cut -c1-24 | tr '\n' ' '; }
for g in $(seq 1 "${1:-3}"); do
	i=0; while [ -n "$(pgrep -f 'qemu-system-x86_64 -name h2bios')" ] && [ $i -lt 30 ]; do i=$((i+1)); sleep 1; done
	L=$(ACCEL=tcg CPU=1 RETE_QEMU="-nic none" sh $Q avvia "$D" </dev/null 2>&1 | sed -n 's/.*console in //p')
	[ -n "$L" ] || { echo "giro $g: QEMU non partito"; continue; }
	esito=""; n=0
	while [ $n -lt 120 ]; do
		sleep 2; n=$((n+1))
		if LC_ALL=C /usr/bin/grep -a -q 'Loading kernel' "$L"; then esito="SUPERA ($((n*2)) s)"; break; fi
	done
	[ -n "$esito" ] || esito="FERMO: $(reg)| ultimo: $(LC_ALL=C tr -cd '\40-\176' < "$L" | LC_ALL=C /usr/bin/grep -a -o 'Autoboot in [0-9]' | tail -1) | console $(stat -f %z "$L") byte"
	echo "giro $g ${2:-}: $esito ($(basename "$L"))"
	sh $Q spegni </dev/null > /dev/null 2>&1
done
