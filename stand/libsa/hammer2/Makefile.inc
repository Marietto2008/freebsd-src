# HAMMER2 reader for the loader (D7).  LZ4 and xxhash come from the same files
# as the kernel module; the CRC is libsa's CRC32C (see h2_crc()), SHA-256 and
# zlib are libsa's own.

.PATH:		${SASRC}/hammer2 ${SYSDIR}/fs/hammer2
SRCS+=		hammer2.c hammer2_lz4.c hammer2_xxhash.c
CFLAGS.hammer2.c+=	-I${SASRC}/hammer2 -I${LDRSRC} ${ZLIB_CFLAGS}
