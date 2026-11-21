.include <bsd.own.mk>

PROG=	fsck_hammer2
SRCS=	fsck_hammer2.c test.c ondisk.c subs.c xxhash.c icrc32.c
MAN=	fsck_hammer2.8

.PATH:	${SRCTOP}/sbin/hammer2 ${SRCTOP}/sys/libkern ${SRCTOP}/sys/fs/hammer2/xxhash

WARNS=	3

CFLAGS+=	-I${SRCTOP}/sys
CFLAGS+=	-I${SRCTOP}/sbin/hammer2

LIBADD+=	md

.include <bsd.prog.mk>
