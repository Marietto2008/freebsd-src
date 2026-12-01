#
# makefs -t hammer2: the kernel's sys/fs/hammer2, built as it is through the
# userland layer h2u (see h2u_kern.h), with its own flags and generated
# headers.  Everything goes into one object, h2u.o, whose only global
# symbols are the interface of h2fs.h and the volume creation of
# newfs_hammer2: the kernel's names (getblk, panic, ...) meet none of
# makefs' own.
#

H2U_DIR=	${SRCDIR}/hammer2
H2U_SYS=	${SRCTOP}/sys
AWK?=		awk

.PATH:	${H2U_DIR} ${H2U_SYS}/fs/hammer2 ${SRCTOP}/sbin/newfs_hammer2 \
	${SRCTOP}/sbin/hammer2 ${H2U_SYS}/libkern

# the kernel's sources, unmodified, and h2u
H2U_SRCS=	hammer2_admin.c hammer2_bulkfree.c hammer2_chain.c \
		hammer2_cluster.c hammer2_flush.c hammer2_freemap.c \
		hammer2_inode.c hammer2_io.c hammer2_ioctl.c hammer2_lz4.c \
		hammer2_ondisk.c hammer2_strategy.c hammer2_subr.c \
		hammer2_vfsops.c hammer2_vnops.c hammer2_xops.c \
		hammer2_xxhash.c
H2U_SRCS+=	vnode_if.c h2u_kfuncs.c
H2U_SRCS+=	h2u_kern.c h2u_vfs.c h2u_buf.c h2u_fs.c
# newfs_hammer2's volume creation, as a userland program
H2U_NEWFS=	mkfs_hammer2.c ondisk.c subs.c icrc32.c

# generated from the kernel's headers and sources
H2U_GEN=	h2u_consts.h h2u_decls.h vnode_if.h vnode_if_newproto.h \
		vnode_if_typedef.h h2u-include/sys/taskqueue.h

h2u_consts.h: h2u_genconsts.sh
	sh ${.ALLSRC} ${H2U_SYS} > ${.TARGET}
h2u_decls.h: h2u_genconsts.sh vnode_if.h
	sh ${.ALLSRC:M*.sh} ${H2U_SYS} decls > ${.TARGET}
h2u_kfuncs.c: h2u_genfuncs.sh
	sh ${.ALLSRC} ${H2U_SYS} > ${.TARGET}
vnode_if.c: ${H2U_SYS}/tools/vnode_if.awk ${H2U_SYS}/kern/vnode_if.src
	${AWK} -f ${.ALLSRC} -c
vnode_if.h vnode_if_newproto.h vnode_if_typedef.h: \
    ${H2U_SYS}/tools/vnode_if.awk ${H2U_SYS}/kern/vnode_if.src
	${AWK} -f ${.ALLSRC} -h
	${AWK} -f ${.ALLSRC} -p
	${AWK} -f ${.ALLSRC} -q
# the kernel's taskqueue.h refuses userland: the same without that guard
h2u-include/sys/taskqueue.h: ${H2U_SYS}/sys/taskqueue.h
	mkdir -p ${.TARGET:H}
	sed '/^#ifndef _KERNEL$$/,/^#endif$$/d' ${.ALLSRC} > ${.TARGET}

H2U_CFLAGS=	${CFLAGS:M-O*} ${CFLAGS:M-g*} ${CFLAGS:M-f*} \
		-Werror=implicit-function-declaration \
		-Wno-pointer-sign -Wno-address-of-packed-member
H2U_KCFLAGS=	${H2U_CFLAGS} -DINVARIANTS -D_KVM_VNODE -D_WANT_MOUNT \
		-D_WANT_UCRED -I${.OBJDIR}/h2u-include -I${.OBJDIR} \
		-I${H2U_DIR} -I${H2U_SYS} -I${H2U_SYS}/fs/hammer2 \
		-include h2u_kern.h
# three names newfs_hammer2's ondisk.c and subs.c share with the kernel
H2U_NCFLAGS=	${H2U_CFLAGS} -I${H2U_SYS} -I${SRCTOP}/sbin/hammer2 \
		-Dhammer2_get_volume=h2mkfs_get_volume \
		-Dhammer2_init_volumes=h2mkfs_init_volumes \
		-Dhammer2_breftype_to_str=h2mkfs_breftype_to_str

H2U_OBJS=
.for _s in ${H2U_SRCS}
H2U_OBJS+=	${_s:R}.h2uo
${_s:R}.h2uo: ${_s} ${H2U_GEN}
	${CC} ${H2U_KCFLAGS} -c ${.ALLSRC:M*.c} -o ${.TARGET}
.endfor
.for _s in ${H2U_NEWFS}
H2U_OBJS+=	${_s:R}.h2uo
${_s:R}.h2uo: ${_s}
	${CC} ${H2U_NCFLAGS} -c ${.ALLSRC:M*.c} -o ${.TARGET}
.endfor

h2u.o: ${H2U_OBJS}
	${LD} -r -o ${.TARGET}.r ${H2U_OBJS}
	${OBJCOPY} --wildcard --keep-global-symbol='h2fs_*' \
	    --keep-global-symbol='hammer2_mkfs*' ${.TARGET}.r ${.TARGET}

OBJS+=		h2u.o
CLEANFILES+=	${H2U_GEN} h2u_kfuncs.c vnode_if.c ${H2U_OBJS} h2u.o h2u.o.r
CLEANDIRS+=	h2u-include

SRCS+=		hammer2.c
CFLAGS+=	-DHAVE_HAMMER2
CFLAGS.hammer2.c+= -I${H2U_SYS} -I${SRCTOP}/sbin/hammer2 \
		-I${SRCTOP}/sbin/newfs_hammer2
LIBADD+=	md z
