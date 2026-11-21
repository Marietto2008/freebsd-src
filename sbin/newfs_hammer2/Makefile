.include <bsd.own.mk>

PROG=	newfs_hammer2
SRCS=	newfs_hammer2.c mkfs_hammer2.c ondisk.c subs.c xxhash.c icrc32.c
MAN=	newfs_hammer2.8

.PATH:	${SRCTOP}/sbin/hammer2 ${SRCTOP}/sys/libkern ${SRCTOP}/sys/fs/hammer2/xxhash

WARNS=	3

CFLAGS+=	-I${SRCTOP}/sys
CFLAGS+=	-I${SRCTOP}/sbin/hammer2

.include <bsd.prog.mk>
