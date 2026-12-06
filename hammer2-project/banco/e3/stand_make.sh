#!/bin/sh
# stand_make.sh [target...] -- E3 (avvio BIOS): costruisce una cartella di stand dentro il buildenv dell'albero
# (toolchain e librerie del buildworld in obj/). D=cartella relativa a src (default stand/libsa32), target di
# default «all». Registro in registri/estensioni-20261206/stand-<cartella>.txt.   [claude 06/12/2026]
set -eu
H=/mnt/linuxulator2/vm/hammer2
export MAKEOBJDIRPREFIX=$H/obj SRCCONF=$H/banco/src.conf __MAKE_CONF=/dev/null SRC_ENV_CONF=/dev/null
T=${*:-all}
D=${D:-stand/libsa32}
R=$H/registri/estensioni-20261206/stand-$(echo "$D" | tr / _).txt
make -C $H/src buildenv BUILDENV_SHELL="sh -c 'cd $D && make $T'" > "$R" 2>&1 \
    && echo "make $T in $D: riuscito ($R)" || { tail -40 "$R"; echo "make $T in $D: FALLITO ($R)"; exit 1; }
