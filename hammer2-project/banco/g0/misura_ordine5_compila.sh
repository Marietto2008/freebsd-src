#!/bin/sh
# misura_scan_compila.sh -- DENTRO la VM: prova che lo script DTrace di misura_scan.sh compili (dtrace -e,
# niente sonde attivate). Estrae il programma tra «dtrace -q ... -n '» e «' &».   [claude 25/11/2026]
kldstat -q -m dtrace || kldload dtraceall
P=$(awk '/^dtrace /{f=1; next} /^'"'"' &$/{f=0} f' /root/g0/misura_ordine5.sh | sed 's/'"'"'"\$SEC"'"'"'/600/')
dtrace -Z -e -n "$P" && echo COMPILA
