/*-
 * SPDX-License-Identifier: BSD-2-Clause
 *
 * Copyright (c) 2026 Marietto
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions
 * are met:
 * 1. Redistributions of source code must retain the above copyright
 *    notice, this list of conditions and the following disclaimer.
 * 2. Redistributions in binary form must reproduce the above copyright
 *    notice, this list of conditions and the following disclaimer in the
 *    documentation and/or other materials provided with the distribution.
 *
 * THIS SOFTWARE IS PROVIDED BY THE AUTHOR AND CONTRIBUTORS ``AS IS'' AND
 * ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
 * IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
 * ARE DISCLAIMED.  IN NO EVENT SHALL THE AUTHOR OR CONTRIBUTORS BE LIABLE
 * FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
 * DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS
 * OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION)
 * HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT
 * LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY
 * OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF
 * SUCH DAMAGE.
 */

/*
 * h2u_kern.h: what sys/fs/hammer2 needs from the kernel, for the userland
 * build of makefs -t hammer2.  Included (-include) before every source of
 * sys/fs/hammer2, which are compiled unmodified.
 *
 * The structures are the kernel's own, exposed to userland by _KVM_VNODE,
 * _WANT_MOUNT and _WANT_UCRED; this header only adds the declarations and
 * macros the kernel keeps behind _KERNEL, and the single-threaded
 * implementations live in h2u_*.c.  Constants are taken from the kernel
 * headers' values and must stay equal to them.
 */

#ifndef _H2U_KERN_H_
#define	_H2U_KERN_H_

/* the system headers first: the macros below rename kernel interfaces */
#include <sys/param.h>
#include <sys/types.h>
#include <sys/errno.h>
#include <sys/queue.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/uuid.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include <machine/atomic.h>
#include <sys/kassert.h>	/* its kernel KASSERT is copied in h2u_consts.h */
#include <sys/bio.h>
#include <sys/dirent.h>
#include <sys/disk_zone.h>
#include <sys/ktr.h>
#include <sys/mount.h>
#include <sys/sdt.h>		/* its kernel branch is copied in h2u_consts.h */
#include <sys/uio.h>
#include <sys/vnode.h>
#include <vm/vm.h>

/* named first in the kernel prototypes below: declared here at file scope */
/* makefs' ffs.c has its own panic(): hammer2's is h2u's */
#define	panic		h2u_panic

/* the one thread; the generated headers below already name it */
struct thread;
extern struct thread *h2u_curthread;
#define	curthread	h2u_curthread

struct knlist;
struct malloc_type;
struct mntarg;
struct nameidata;
struct sysctl_req;
struct vn_clusterw;

#include "h2u_consts.h"

/* the vnode interface, generated from sys/kern/vnode_if.src as the kernel does */
typedef void vop_getpages_iodone_t(void *, vm_page_t *, int, int);
#include "vnode_if_typedef.h"
#include "vnode_if.h"		/* includes vnode_if_newproto.h */
#include "h2u_decls.h"		/* kernel functions and variables */
/*
 * In the kernel a SYSINIT registers each vop_vector, resolving the
 * operations it inherits; h2u collects them in a linker set and registers
 * them with the same vfs_vector_op_register() (vnode_if.c) at start.
 */
#include <sys/linker_set.h>
#define	VFS_VOP_VECTOR_REGISTER(vnodeops)				\
	DATA_SET(h2u_vop_vectors, vnodeops)

/* in the kernel bwrite() is an inline over the bufobj's ops: h2u has its own */
int	bwrite(struct buf *);

/*
 * Kernel memory: malloc(9) types, uma(9) zones.  Defined after the system
 * headers, which declare the libc malloc(3) these replace in hammer2.
 */
#include <sys/malloc.h>	/* struct malloc_type, M_* flags */
#define	MALLOC_DECLARE(type)	extern struct malloc_type type[1]
#define	MALLOC_DEFINE(type, shortdesc, longdesc)			\
	struct malloc_type type[1] = { { .ks_shortdesc = shortdesc } }
MALLOC_DECLARE(M_TEMP);
void	*h2u_malloc(size_t, struct malloc_type *, int);
void	*h2u_realloc(void *, size_t, struct malloc_type *, int);
void	 h2u_free(void *, struct malloc_type *);
char	*h2u_strdup(const char *, struct malloc_type *);
/* the libc ones, for the code that has both paths (xxhash, lz4) */
void	*h2u_libc_malloc(size_t);
void	 h2u_libc_free(void *);
char	*h2u_libc_strdup(const char *);
/* pick the kernel or the libc function by the number of arguments */
#define	H2U_ARG3(_1, _2, _3, n, ...)	n
#define	H2U_ARG2(_1, _2, n, ...)	n
#define	malloc(...)	H2U_ARG3(__VA_ARGS__, h2u_malloc, h2u_bad, \
			    h2u_libc_malloc)(__VA_ARGS__)
#define	free(...)	H2U_ARG2(__VA_ARGS__, h2u_free, \
			    h2u_libc_free)(__VA_ARGS__)
#define	strdup(...)	H2U_ARG2(__VA_ARGS__, h2u_strdup, \
			    h2u_libc_strdup)(__VA_ARGS__)
#define	realloc(p, size, type, flags)	h2u_realloc((p), (size), (type), (flags))

/* INVARIANTS stays on: hammer2's assertions abort makefs */
#define	__diagused

/* Time and the scheduler: one thread, a clock that does not matter. */
extern int	ticks;
extern int	hz;
extern u_long	maxphys;

/*
 * Locks.  In the kernel sx_xlock() and the others are macros over
 * _sx_xlock(sx, opts, file, line) and friends; h2u implements the interface
 * of sx(9), mutex(9), rwlock(9) and lockmgr(9) as functions, for one thread:
 * a lock taken twice where the kernel would block aborts makefs.
 */
struct sx;
struct mtx;
struct rwlock;
struct lock;
void	sx_init(struct sx *, const char *);
void	sx_init_flags(struct sx *, const char *, int);
void	sx_destroy(struct sx *);
void	sx_xlock(struct sx *);
void	sx_slock(struct sx *);
int	sx_try_xlock(struct sx *);
int	sx_try_slock(struct sx *);
int	sx_try_upgrade(struct sx *);
void	sx_xunlock(struct sx *);
void	sx_sunlock(struct sx *);
void	sx_unlock(struct sx *);
int	sx_xlocked(struct sx *);
void	sx_assert(const struct sx *, int);
int	sx_sleep(const void *, struct sx *, int, const char *, int);
void	mtx_init(struct mtx *, const char *, const char *, int);
void	mtx_destroy(struct mtx *);
void	mtx_lock(struct mtx *);
void	mtx_unlock(struct mtx *);
void	rw_rlock(struct rwlock *);
void	rw_runlock(struct rwlock *);
int	lockmgr(struct lock *, u_int, struct mtx *);
/* _lockmgr_disown() in the kernel: one thread owns everything anyway */
void	h2u_buf_kernproc(struct buf *);
#define	BUF_KERNPROC(bp)	h2u_buf_kernproc(bp)
#define	cpu_spinwait()		do { } while (0)

/* Sleeping: tsleep() and pause() are macros or inlines over _sleep(). */
int	tsleep(const void *, int, const char *, int);
/* pause(3) of libc has the same name: unistd.h is included above */
int	h2u_pause(const char *, int);
#define	pause(wmesg, timo)	h2u_pause((wmesg), (timo))
/* no signals reach makefs while it is inside hammer2 */
#define	SIGPENDING(td)		0
int	vm_page_count_severe(void);

/* GEOM: the topology lock is an sx in the kernel, a macro over it. */
void	g_topology_lock(void);
void	g_topology_unlock(void);

/* copyout() is a macro over the sanitizer interceptors in the kernel. */
int	copyout(const void *, void *, size_t);

/*
 * namei(9): hammer2 looks up the device path given to mount; in makefs that
 * is the image.  NDINIT is a macro over NDINIT_ALL with capability rights.
 */
struct nameidata;
void	h2u_ndinit(struct nameidata *, u_long, uint64_t, enum uio_seg,
	    const char *);
void	h2u_ndfree_pnbuf(struct nameidata *);
#define	NDINIT(ndp, op, flags, segflg, namep)				\
	h2u_ndinit((ndp), (op), (flags), (segflg), (namep))
#define	NDFREE_PNBUF(ndp)	h2u_ndfree_pnbuf(ndp)

/* sysctl(9), modules and VFS registration: nothing to register. */
#define	SYSCTL_DECL(name)
#define	SYSCTL_NODE(...)
#define	SYSCTL_INT(...)
#define	SYSCTL_UINT(...)
#define	SYSCTL_LONG(...)
#define	SYSCTL_ULONG(...)
#define	SYSCTL_QUAD(...)
#define	SYSCTL_PROC(...)
#define	SYSCTL_STRING(...)
/* the vfsops are static: VFS_SET publishes them as h2u_vfsops_<fsname> */
#define	VFS_SET(ops, fsname, flags)					\
	struct vfsops *h2u_vfsops_##fsname = &(ops)
#define	MODULE_VERSION(module, version)
#define	MODULE_DEPEND(...)

#endif /* !_H2U_KERN_H_ */
