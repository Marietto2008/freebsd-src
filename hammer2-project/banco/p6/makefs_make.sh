#!/bin/sh
# makefs_make.sh [target...] -- P6 (b) tappa 5: costruisce usr.sbin/makefs col suo Makefile (hammer2/Makefile.inc),
# dentro il buildenv dell'albero (toolchain e librerie interne del buildworld in obj/). Default: obj all.
# Registro in registri/p6-20261201/makefs-make.txt.   [claude 01/12/2026]
set -eu
H=/mnt/linuxulator2/vm/hammer2
export MAKEOBJDIRPREFIX=$H/obj SRCCONF=$H/banco/src.conf __MAKE_CONF=/dev/null SRC_ENV_CONF=/dev/null
T=${*:-obj all}
D=${D:-usr.sbin/makefs}	# un'altra cartella dell'albero: D=sbin/newfs_hammer2
make -C $H/src buildenv BUILDENV_SHELL="sh -c 'cd $D && make $T'" \
    > $H/registri/p6-20261201/makefs-make.txt 2>&1 && echo "make $T in $D: riuscito" || { tail -30 $H/registri/p6-20261201/makefs-make.txt; exit 1; }
