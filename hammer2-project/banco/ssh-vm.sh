#!/bin/sh
# ssh-vm.sh -- ssh verso la VM di prova del progetto HAMMER2 (root, chiave, senza prompt)
# L'indirizzo viene dal DHCP e puo' cambiare (25/11/2026: DHCPNAK su .60, assegnato .53): VM_IP lo sceglie, altrimenti
# banco/vm-ip (una riga) se c'e', altrimenti .60. La chiave dell'host si controlla sempre sotto il nome h2prova
# (HostKeyAlias), cosi' un indirizzo nuovo non la fa rifiutare.  [claude]
B=/mnt/linuxulator2/vm/hammer2/banco
IP=${VM_IP:-$(cat $B/vm-ip 2>/dev/null)}
exec ssh -o UserKnownHostsFile=$B/known_hosts -o HostKeyAlias=h2prova -o BatchMode=yes -o ConnectTimeout=10 \
    root@${IP:-192.0.2.60} "$@"
