#!/bin/sh
# console_doppia.sh -- dentro la VM installata: console del loader e del kernel sia sulla seriale sia sullo schermo
# (efi), in tutti i BE, per vederla anche dalla finestra VNC.   [claude 01/12/2026]
set -eu
imposta() {
	f="$1/boot/loader.conf"
	[ -f "$f" ] || { echo "manca $f"; return 1; }
	grep -v '^console=\|^boot_multicons=' "$f" >| "$f.nuovo" || :
	printf 'console="comconsole,efi"\nboot_multicons="YES"\n' >> "$f.nuovo"
	cat "$f.nuovo" >| "$f"
	echo "== $f"; cat "$f"
}
imposta ""
r=$(mount -p | awk '$2 == "/" {print $1}'); r=${r##*@}
for be in $(hammer2be list | awk 'NR > 1 {print $1}'); do
	[ "$be" = "$r" ] && continue
	d=$(hammer2be mount "$be")
	[ -n "$d" ] && [ -d "$d" ] && imposta "$d"
	hammer2be umount "$be"
done
