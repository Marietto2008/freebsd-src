#!/bin/sh
# makefs_compila.sh -- P6 (b): compila in userland tutti i sorgenti di sys/fs/hammer2 con lo strato h2u (senza
# collegare) e raggruppa gli errori per identificatore. Uscita: obj-host/makefs-h2/errori.txt.   [claude 01/12/2026]
S=/mnt/linuxulator2/vm/hammer2/src
O=/mnt/linuxulator2/vm/hammer2/obj-host/makefs-h2${SAN:+-san}
SANF=${SAN:+-fsanitize=address,undefined -fno-omit-frame-pointer -g}
mkdir -p $O
sh $S/usr.sbin/makefs/hammer2/h2u_genconsts.sh $S/sys >| $O/h2u_consts.h || exit 1
sh $S/usr.sbin/makefs/hammer2/h2u_genconsts.sh $S/sys decls >| $O/h2u_decls.h || exit 1
# kernel headers with a userland #error: the same header without that guard
mkdir -p $O/include/sys
sed '/^#ifndef _KERNEL$/,/^#endif$/d' $S/sys/sys/taskqueue.h >| $O/include/sys/taskqueue.h
# the vnode interface, generated as the kernel build does it
(cd $O && for o in -h -p -q -c; do awk -f $S/sys/tools/vnode_if.awk $S/sys/kern/vnode_if.src $o; done) || exit 1
: >| $O/errori.txt
for f in $S/sys/fs/hammer2/*.c $O/vnode_if.c; do
	cc -c $SANF -o $O/$(basename $f .c).o -ferror-limit=0 -Werror=implicit-function-declaration -Wno-pointer-sign -Wno-address-of-packed-member \
	    -DINVARIANTS -D_KVM_VNODE -D_WANT_MOUNT -D_WANT_UCRED -I$O/include -I$O -I$S/usr.sbin/makefs/hammer2 -I$S/sys -I$S/sys/fs/hammer2 \
	    -include h2u_kern.h $f 2>&1 | grep 'error:' >> $O/errori.txt
done
echo "errori: $(wc -l < $O/errori.txt), file compilati: $(ls $O/*.o 2>/dev/null | wc -l)"
grep -o "undeclared identifier '[^']*'\|unknown type name '[^']*'\|undeclared function '[^']*'\|no member named '[^']*' in '[^']*'\|incomplete type '[^']*'\|incomplete definition of type '[^']*'" $O/errori.txt | sort | uniq -c | sort -rn | head -${1:-40}
