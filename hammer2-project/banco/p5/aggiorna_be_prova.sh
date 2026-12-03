#!/bin/sh
# aggiorna_be_prova.sh -- dentro la VM h2uefi: il hammer2be nuovo (/root/hammer2be) anche nel BE che non gira.
set -eu
install -m 555 /root/hammer2be /sbin/hammer2be
r=$(mount -p | awk '$2 == "/" {print $1}'); r=${r##*@}
for be in ROOT ROOT.prova; do
	[ "$be" = "$r" ] && continue
	d=$(hammer2be mount $be)
	install -m 555 /root/hammer2be $d/sbin/hammer2be
	sha256 -q /sbin/hammer2be $d/sbin/hammer2be
	hammer2be umount $be
done
hammer2be list
