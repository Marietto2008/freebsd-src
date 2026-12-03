#!/bin/sh
# vmv.sh = vm.sh per la seconda VM h2v4 (V4/V8, g4v.sh): IP dall'arp col MAC 58:9c:fc:00:27:01,
# chiave host h2p6root. Argomenti come ssh.   [claude 01/12/2026]
IP=$(arp -an | grep -i '58:9c:fc:00:27:01' | sed -n 's/.*(\([0-9.]*\)).*/\1/p' | head -1)
[ -n "$IP" ] || { echo "IP di h2v4 sconosciuto" >&2; exit 255; }
G1_IP=$IP G1_ALIAS=${G1_ALIAS:-h2v4} exec sh /mnt/linuxulator2/vm/hammer2/banco/ssh-g1.sh "$@"
