#!/bin/sh
# lunghe.sh -- G0, dentro la VM: fsx su /mnt/h2a e stress2 (marcus.cfg: carichi da filesystem e pressione di memoria)
# su /mnt/h2b, in parallelo, per ORE (default 24). Registri in /root/g0. Ognuno scrive FINE <rc> alla fine.
set -eu
G=/root/g0
ORE=${ORE:-24}
PAUSA=${PAUSA:-60}   # secondi fra due giri di bulkfree (28/11: 15 per fsx sull SSD)
TS=$(date +%Y%m%d-%H%M%S)
mkdir -p /mnt/h2a/fsx /mnt/h2b/stressX
daemon -o "$G/fsx-$TS.log" /bin/sh -c "timeout ${ORE}h $G/src/fsx/fsx -q -p 1000000 -S 0 /mnt/h2a/fsx/fsxfile; echo FINE rc=\$?"
daemon -o "$G/stress2-$TS.log" /bin/sh -c "cd $G/src/stress2 && RUNDIR=/mnt/h2b/stressX runRUNTIME=${ORE}h ./run.sh marcus.cfg; echo FINE rc=\$?"
# HAMMER2 e' copy-on-write e recupera lo spazio solo con bulkfree (due passate): senza, fsx riempie 16 GB in un'ora
# e si ferma su ENOSPC. Ogni minuto (fsx ricicla circa 2 GB al minuto), sotto il carico (prova "bulkfree under load").
daemon -o "$G/bulkfree-$TS.log" /bin/sh -c "fine=\$((\$(date +%s) + ${ORE} * 3600)); while [ \$(date +%s) -lt \$fine ]; do for m in /mnt/h2a /mnt/h2b; do echo \"\$(date +%T) \$m prima: \$(df -k \$m | awk 'NR==2 {print \$3}') KB\"; hammer2 bulkfree \$m > /dev/null 2>&1 || echo \"bulkfree \$m rc=\$?\"; echo \"\$(date +%T) \$m dopo: \$(df -k \$m | awk 'NR==2 {print \$3}') KB\"; done; sleep ${PAUSA:-60}; done; echo FINE"
echo "avviati per ${ORE} ore: $G/fsx-$TS.log  $G/stress2-$TS.log  $G/bulkfree-$TS.log"
