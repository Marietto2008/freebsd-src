#!/bin/sh
# rompi_be.sh -- G5.6, dentro la VM h2uefi: un «aggiornamento rotto» apposta: BE rotto creato dal BE in esecuzione, il
# suo kernel sostituito con un file non ELF, poi activate rotto (permanente).   [claude 01/12/2026]
set -eu
hammer2be create rotto
hammer2be mount rotto /mnt
printf 'questo non e un kernel\n' >| /mnt/boot/kernel/kernel
ls -la /mnt/boot/kernel/kernel
hammer2be umount rotto
hammer2be activate rotto
hammer2be list
sync
