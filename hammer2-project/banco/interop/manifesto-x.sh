#!/bin/sh
# manifesto-x.sh DIR -- interop (brief 5.2): il manifesto di P6 ridotto ai campi che FreeBSD e DragonFly scrivono e
# leggono allo stesso modo: percorso|tipo|modo|uid|gid|dimensione|mtime (secondi)|sha256. Una riga per voce, ordinate.
# Per le directory dimensione e sha256 sono '-'. Gira su FreeBSD e su DragonFly (stat -f, sha256 -q).  [claude 03/12/2026]
set -eu
cd "${1:?cartella}"
find . -print0 | sort -z | xargs -0 stat -f '%N|%HT|%Mp%Lp|%u|%g|%z|%m' |
while IFS='|' read -r n t m u g z mt; do
	case "$t" in
	Directory) z=-; s=- ;;
	"Regular File") s=$(sha256 -q "$n") ;;
	*) s=- ;;
	esac
	echo "$n|$t|$m|$u|$g|$z|$mt|$s"
done
