#!/bin/sh
# vm.sh -- ssh verso la VM h2uefi di P6 (p6-inst.img, ambiente di boot ROOT): IP dall'arp col MAC 58:9c:fc:00:26:01,
# chiave host h2p6root. Argomenti come ssh.   [claude 01/12/2026]
IP=$(arp -an | grep -i '58:9c:fc:00:26:01' | sed -n 's/.*(\([0-9.]*\)).*/\1/p' | head -1)
[ -n "$IP" ] || { echo "IP di h2uefi sconosciuto" >&2; exit 255; }
G1_IP=$IP G1_ALIAS=${G1_ALIAS:-h2p6root} exec sh /mnt/linuxulator2/vm/hammer2/banco/ssh-g1.sh "$@"
