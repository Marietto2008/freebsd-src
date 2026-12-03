#!/bin/sh
# prova_c3f_catena.sh -- G3 C3f, variante E: la copia di una COPIA ancora in cache. x scritto con dd; y = cp x y;
# subito z = cp y z (z nuovo, o z esistente da 3 GiB); poi la stessa catena con sync fra le due copie.
# Si misura anche SEEK_DATA su y (lseek dalla shell non c'e': si usa la dimensione allocata e un piccolo programma C).
set -u
D=/var/g6; mkdir -p $D; cd $D || exit 1
cat > sd.c <<'FINE_SD'
#include <fcntl.h>
#include <stdio.h>
#include <unistd.h>
int main(int c, char **v) { int fd = open(v[1], O_RDONLY); off_t d = lseek(fd, 0, SEEK_DATA), h = lseek(fd, 0, SEEK_HOLE);
	printf("SEEK_DATA(0)=%jd SEEK_HOLE(0)=%jd", (intmax_t)d, (intmax_t)h); return 0; }
FINE_SD
cc -o sd sd.c 2>/dev/null || cc -include stdint.h -o sd sd.c
fresca() { truncate -s 3g "$1"; printf 'HAMMER2X' | dd of="$1" bs=1 seek=0 conv=notrunc 2>/dev/null
	printf 'HAMMER2Y' | dd of="$1" bs=1 seek=2147483648 conv=notrunc 2>/dev/null; }
esito() { a=$(sha256 -q "$1" | cut -c1-12); b=$(sha256 -q "$2" | cut -c1-12); if [ "$a" = "$b" ]; then echo UGUALI; else echo "DIVERSE ($a/$b)"; fi; }
for g in 1 2 3; do
	fresca x; cp x y; echo "E$g x fresco: $(./sd x) | y=cp x: $(./sd y)"
	cp y z-nuovo$g; echo "E$g   cp y -> z nuovo:      $(esito y z-nuovo$g)"
	fresca zz; sync; sleep 3; fresca x; cp x y; cp y zz; echo "E$g   cp y -> zz esistente: $(esito y zz)"
	fresca x; cp x y; sync; sleep 6; echo "E$g   dopo sync y: $(./sd y)"; cp y z-sync$g; echo "E$g   cp y -> z (sync prima): $(esito y z-sync$g)"
done
