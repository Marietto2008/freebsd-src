#!/bin/sh
# manifesto.sh DIR -- P6 (b) tappa 4: una riga per voce, ordinate: percorso|tipo|modo|uid|gid|nlink|dimensione|
# mtime|atime|birthtime|flag|destinazione|sha256. Per le directory nlink e dimensione sono '-'. Gira sull'host e
# nella VM (stat(1) e sha256(1) di FreeBSD).   [claude 01/12/2026]
set -eu
cd "${1:?cartella}"
find . -print0 | sort -z | xargs -0 stat -f '%N|%HT|%Mp%Lp|%u|%g|%l|%z|%.9Fm|%.9Fa|%.9FB|%Sf|%Y' |
while IFS='|' read -r n t m u g l z mt at bt f y; do
	case "$t" in
	Directory) l=-; z=-; s=- ;;
	"Regular File") s=$(sha256 -q "$n") ;;
	*) s=- ;;
	esac
	echo "$n|$t|$m|$u|$g|$l|$z|$mt|$at|$bt|$f|$y|$s"
done
