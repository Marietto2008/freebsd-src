#!/bin/sh
# pjdfstest.sh -- G0, dentro la VM: pjdfstest (tests/sys/pjdfstest) con kyua, cartella di lavoro su /mnt/h2a.
set -eu
G=/root/g0
TS=$(date +%Y%m%d-%H%M%S)
W=/mnt/h2a/kyua-$TS
mkdir -p "$W"
cd "$W"
export TMPDIR=$W
kyua test -r "$G/pjdfstest-$TS.db" -k /usr/tests/sys/pjdfstest/Kyuafile > "$G/pjdfstest-$TS.txt" 2>&1 || true
kyua report -r "$G/pjdfstest-$TS.db" --verbose --results-filter broken,failed > "$G/pjdfstest-$TS-falliti.txt" 2>&1 || true
tail -4 "$G/pjdfstest-$TS.txt"
echo "dettagli: $G/pjdfstest-$TS-falliti.txt"
