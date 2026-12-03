#!/bin/sh
# V1 (brief §6): per ogni funzione del kernel usata da HAMMER2 (registri/v1-20261203/kpi-funzioni.txt, da nm -u dei
# file oggetto), il file che la definisce in main 5ddfe1e e i commit che ne hanno cambiato il corpo dalla diramazione
# di stable/14 (aee253d8a7ae, 24/08/2023). Uscita: una riga per funzione: nome|file|n.commit|elenco breve.
# [claude 03/12/2026]
set -u
G=/mnt/linuxulator2/vm/freebsd-main-src
V=/mnt/linuxulator2/vm/hammer2/registri/v1-20261203
A=aee253d8a7ae
B=5ddfe1e2e
cd "$G"
while read -r f; do
	# nome C: toglie i suffissi _APV/_desc e i prefissi interni dei lock (__mtx_lock_flags -> __mtx_lock_flags)
	case "$f" in M_*|*_desc|*_APV|sysctl___*|default_vnodeops|fifo_specops|g_vfs_bufops|cap_no_rights|desiredvnodes|hz|ticks|tick_sbt|nbuf|hibufspace|maxphys|namei_zone|topology_lock)
		echo "$f|variabile o descrittore|-|"; continue ;;
	esac
	file=$(git grep -l -E "^${f}\(" "$B" -- sys/kern sys/vm sys/geom sys/libkern sys/fs/fifofs sys/security sys/crypto sys/contrib/zlib sys/cam sys/dev 2>/dev/null | head -1 | sed "s/^$B://")
	if [ -z "$file" ]; then echo "$f|definizione non trovata|-|"; continue; fi
	c=$(git log --format='%h %s' "$A..$B" -L ":^$f(:$file" --no-patch 2>/dev/null | /usr/bin/grep -E '^[0-9a-f]{7,} ')
	n=$(printf '%s' "$c" | /usr/bin/grep -c . || true)
	echo "$f|$file|$n|$(printf '%s' "$c" | tr '\n' ';' | cut -c1-600)"
done < "$V/kpi-funzioni.txt"
