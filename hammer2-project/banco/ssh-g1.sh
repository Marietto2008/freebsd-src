#!/bin/sh
# ssh-g1.sh -- ssh verso la VM h2radice di G1 (root, chiave). IP: G1_IP, altrimenti da arp col MAC della VM.
# G1_ALIAS: nome della chiave host (h2radice = radice di G1, h2radice-g3 = radice di G3: chiavi diverse).
B=/mnt/linuxulator2/vm/hammer2/banco
IP=${G1_IP:-$(arp -an | grep -i '58:9c:fc:00:20:01' | sed -n 's/.*(\([0-9.]*\)).*/\1/p' | head -1)}
[ -n "$IP" ] || { echo "IP di h2radice sconosciuto" >&2; exit 255; }
exec ssh -o UserKnownHostsFile=$B/known_hosts -o StrictHostKeyChecking=accept-new -o HostKeyAlias=${G1_ALIAS:-h2radice} \
    -o BatchMode=yes -o ConnectTimeout=10 root@$IP "$@"
