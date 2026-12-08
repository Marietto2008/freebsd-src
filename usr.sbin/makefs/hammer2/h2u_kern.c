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
 * h2u_kern.c: the kernel services sys/fs/hammer2 uses that are not about
 * files or buffers, for one thread: memory, uma(9) zones, locks, sleeping,
 * credentials and privileges, uuids, uio(9), taskqueue(9).
 *
 * makefs runs hammer2 in a single thread.  Where the kernel would make the
 * thread wait for another one (a lock held, a sleep without timeout) there
 * is no other thread to wait for: that is a bug in the caller or in h2u,
 * and h2u panics with the name of the lock instead of hanging.  The lock
 * checks are those of a WITNESS kernel: every holder is curthread.
 */

#include <sys/param.h>
#include <sys/systm.h>
#include <sys/lock.h>
#include <sys/_lockmgr.h>
#include <sys/_mutex.h>
#include <sys/_rwlock.h>
#include <sys/_sx.h>
#include <sys/_task.h>
#include <sys/buf.h>
#include <sys/proc.h>
#include <sys/kthread.h>
#include <sys/taskqueue.h>
#include <sys/ucred.h>
#include <vm/uma.h>

#include <err.h>

/* Time: a clock that advances only when hammer2 sleeps with a timeout. */
int	ticks;
int	hz = 1000;			/* the GENERIC default */
u_long	maxphys = MAXPHYS;
/* buffer cache and vnode sizing, as a GENERIC kernel with 4 GB computes */
int	nbuf = 25000;
long	hibufspace = 25000L * 16384;
u_long	desiredvnodes = 100000;

/* The one thread, its process and its credential: root. */
static struct ucred h2u_cred0 = { .cr_ref = 1, .cr_ngroups = 0 };
static struct proc h2u_proc0;
static struct thread h2u_thread0 = {
	.td_proc = &h2u_proc0,
	.td_ucred = &h2u_cred0,
	.td_name = "makefs",
};
struct thread *h2u_curthread = &h2u_thread0;

/*
 * panic(9): makefs stops.  abort() leaves a core and keeps the stack for
 * the debugger and the sanitizers.
 */
void
panic(const char *fmt, ...)
{
	va_list ap;

	fflush(stdout);
	fprintf(stderr, "makefs: hammer2 panic: ");
	va_start(ap, fmt);
	vfprintf(stderr, fmt, ap);
	va_end(ap);
	fprintf(stderr, "\n");
	abort();
}

void
kassert_panic(const char *fmt, ...)
{
	va_list ap;

	fflush(stdout);
	fprintf(stderr, "makefs: hammer2 assertion: ");
	va_start(ap, fmt);
	vfprintf(stderr, fmt, ap);
	va_end(ap);
	fprintf(stderr, "\n");
	abort();
}

/*
 * malloc(9).  M_WAITOK never fails in the kernel: out of memory here is
 * fatal.  The libc functions keep their names behind the macros of
 * h2u_kern.h, so they are called through the h2u_libc_* wrappers below.
 */
MALLOC_DEFINE(M_TEMP, "temp", "misc temporary data buffers");

#undef	malloc
#undef	free
#undef	realloc
#undef	strdup

void *
h2u_malloc(size_t size, struct malloc_type *type __unused, int flags)
{
	void *p;

	p = (flags & M_ZERO) != 0 ? calloc(1, size) : malloc(size);
	if (p == NULL && (flags & M_NOWAIT) == 0)
		errx(1, "hammer2: out of memory (%zu bytes)", size);
	return (p);
}

void *
h2u_realloc(void *addr, size_t size, struct malloc_type *type __unused,
    int flags)
{
	void *p;

	KASSERT((flags & M_ZERO) == 0, ("realloc with M_ZERO"));
	p = realloc(addr, size);
	if (p == NULL && (flags & M_NOWAIT) == 0)
		errx(1, "hammer2: out of memory (%zu bytes)", size);
	return (p);
}

void
h2u_free(void *addr, struct malloc_type *type __unused)
{

	free(addr);
}

char *
h2u_strdup(const char *s, struct malloc_type *type __unused)
{
	char *p;

	if ((p = strdup(s)) == NULL)
		errx(1, "hammer2: out of memory");
	return (p);
}

void *
h2u_libc_malloc(size_t size)
{

	return (malloc(size));
}

void
h2u_libc_free(void *p)
{

	free(p);
}

char *
h2u_libc_strdup(const char *s)
{

	return (strdup(s));
}

/* uma(9): a zone is a size and its constructors; items come from malloc. */
struct uma_zone {
	const char	*uz_name;
	size_t		 uz_size;
	uma_ctor	 uz_ctor;
	uma_dtor	 uz_dtor;
	uma_init	 uz_init;
	uma_fini	 uz_fini;
	long		 uz_items;	/* allocated and not freed */
};

uma_zone_t
uma_zcreate(const char *name, size_t size, uma_ctor ctor, uma_dtor dtor,
    uma_init uminit, uma_fini fini, int align __unused, uint32_t flags __unused)
{
	uma_zone_t zone;

	zone = h2u_malloc(sizeof(*zone), M_TEMP, M_WAITOK | M_ZERO);
	zone->uz_name = name;
	zone->uz_size = size;
	zone->uz_ctor = ctor;
	zone->uz_dtor = dtor;
	zone->uz_init = uminit;
	zone->uz_fini = fini;
	return (zone);
}

void
uma_zdestroy(uma_zone_t zone)
{

	if (zone->uz_items != 0)
		panic("uma_zdestroy: zone %s has %ld items left",
		    zone->uz_name, zone->uz_items);
	h2u_free(zone, M_TEMP);
}

void *
uma_zalloc_arg(uma_zone_t zone, void *arg, int flags)
{
	void *item;

	item = h2u_malloc(zone->uz_size, M_TEMP, flags);
	if (item == NULL)
		return (NULL);
	if (zone->uz_init != NULL &&
	    zone->uz_init(item, zone->uz_size, flags) != 0)
		panic("uma_zalloc: zone %s: init failed", zone->uz_name);
	if (zone->uz_ctor != NULL &&
	    zone->uz_ctor(item, zone->uz_size, arg, flags) != 0)
		panic("uma_zalloc: zone %s: ctor failed", zone->uz_name);
	zone->uz_items++;
	return (item);
}

void
uma_zfree_arg(uma_zone_t zone, void *item, void *arg)
{

	if (item == NULL)
		return;
	if (zone->uz_dtor != NULL)
		zone->uz_dtor(item, zone->uz_size, arg);
	if (zone->uz_fini != NULL)
		zone->uz_fini(item, zone->uz_size);
	zone->uz_items--;
	h2u_free(item, M_TEMP);
}

/*
 * Locks.  The lock word counts the exclusive recursion depth in its high
 * half and the shared holders in its low half; every holder is curthread.
 */
#define	H2U_XONE	((uintptr_t)1 << 32)
#define	H2U_X(w)	((w) >> 32)
#define	H2U_S(w)	((w) & 0xffffffffUL)

static void
h2u_lock_init(struct lock_object *lo, const char *name, u_int flags)
{

	if ((lo->lo_flags & LO_INITIALIZED) != 0)
		panic("lock \"%s\" %p already initialized", name, lo);
	lo->lo_name = name;
	lo->lo_flags = flags | LO_INITIALIZED;
}

static void
h2u_lock_check(const struct lock_object *lo, const char *op)
{

	if ((lo->lo_flags & LO_INITIALIZED) == 0)
		panic("%s: lock %p not initialized", op, lo);
}

static void __dead2
h2u_wait_forever(const struct lock_object *lo, const char *op)
{

	panic("%s on \"%s\" would wait for another thread: makefs has one",
	    op, lo->lo_name);
}

void
sx_init_flags(struct sx *sx, const char *name, int opts)
{

	h2u_lock_init(&sx->lock_object, name,
	    (opts & SX_RECURSE) != 0 ? LO_RECURSABLE : 0);
	sx->sx_lock = 0;
}

void
sx_init(struct sx *sx, const char *name)
{

	sx_init_flags(sx, name, 0);
}

void
sx_destroy(struct sx *sx)
{

	h2u_lock_check(&sx->lock_object, "sx_destroy");
	if (sx->sx_lock != 0)
		panic("sx_destroy: sx \"%s\" still held",
		    sx->lock_object.lo_name);
	sx->lock_object.lo_flags &= ~LO_INITIALIZED;
}

int
sx_try_xlock(struct sx *sx)
{

	h2u_lock_check(&sx->lock_object, "sx_try_xlock");
	if (H2U_X(sx->sx_lock) != 0) {
		if ((sx->lock_object.lo_flags & LO_RECURSABLE) == 0)
			return (0);
		sx->sx_lock += H2U_XONE;
		return (1);
	}
	if (H2U_S(sx->sx_lock) != 0)
		return (0);
	sx->sx_lock = H2U_XONE;
	return (1);
}

void
sx_xlock(struct sx *sx)
{

	if (H2U_X(sx->sx_lock) != 0 &&
	    (sx->lock_object.lo_flags & LO_RECURSABLE) == 0)
		panic("sx_xlock: recursed on non-recursive sx \"%s\"",
		    sx->lock_object.lo_name);
	if (!sx_try_xlock(sx))
		h2u_wait_forever(&sx->lock_object, "sx_xlock");
}

int
sx_try_slock(struct sx *sx)
{

	h2u_lock_check(&sx->lock_object, "sx_try_slock");
	if (H2U_X(sx->sx_lock) != 0)
		return (0);
	sx->sx_lock++;
	return (1);
}

void
sx_slock(struct sx *sx)
{

	if (!sx_try_slock(sx))
		h2u_wait_forever(&sx->lock_object, "sx_slock");
}

int
sx_try_upgrade(struct sx *sx)
{

	sx_assert(sx, SA_SLOCKED);
	if (H2U_S(sx->sx_lock) != 1)
		return (0);
	sx->sx_lock = H2U_XONE;
	return (1);
}

void
sx_xunlock(struct sx *sx)
{

	sx_assert(sx, SA_XLOCKED);
	sx->sx_lock -= H2U_XONE;
}

void
sx_sunlock(struct sx *sx)
{

	sx_assert(sx, SA_SLOCKED);
	sx->sx_lock--;
}

void
sx_unlock(struct sx *sx)
{

	if (H2U_X(sx->sx_lock) != 0)
		sx_xunlock(sx);
	else
		sx_sunlock(sx);
}

int
sx_xlocked(struct sx *sx)
{

	return (H2U_X(sx->sx_lock) != 0);
}

/* As _sx_assert() of a WITNESS kernel. */
void
sx_assert(const struct sx *sx, int what)
{
	uintptr_t x = H2U_X(sx->sx_lock), s = H2U_S(sx->sx_lock);
	const char *name = sx->lock_object.lo_name;

	h2u_lock_check(&sx->lock_object, "sx_assert");
	switch (what & ~(SA_RECURSED | SA_NOTRECURSED)) {
	case SA_LOCKED:
		if (x == 0 && s == 0)
			panic("Lock %s not locked", name);
		break;
	case SA_SLOCKED:
		if (s == 0)
			panic("Lock %s not share locked", name);
		break;
	case SA_XLOCKED:
		if (x == 0)
			panic("Lock %s not exclusively locked", name);
		break;
	case SA_UNLOCKED:
		if (x != 0 || s != 0)
			panic("Lock %s locked", name);
		return;
	default:
		panic("sx_assert: unknown assertion %d on %s", what, name);
	}
	if ((what & SA_RECURSED) != 0 && x < 2)
		panic("Lock %s not recursed", name);
	if ((what & SA_NOTRECURSED) != 0 && x > 1)
		panic("Lock %s recursed", name);
}

void
mtx_init(struct mtx *m, const char *name, const char *type __unused, int opts)
{

	h2u_lock_init(&m->lock_object, name,
	    (opts & MTX_RECURSE) != 0 ? LO_RECURSABLE : 0);
	m->mtx_lock = 0;
}

void
mtx_destroy(struct mtx *m)
{

	h2u_lock_check(&m->lock_object, "mtx_destroy");
	if (m->mtx_lock != 0)
		panic("mtx_destroy: mutex \"%s\" still held",
		    m->lock_object.lo_name);
	m->lock_object.lo_flags &= ~LO_INITIALIZED;
}

void
mtx_lock(struct mtx *m)
{

	h2u_lock_check(&m->lock_object, "mtx_lock");
	if (m->mtx_lock != 0 &&
	    (m->lock_object.lo_flags & LO_RECURSABLE) == 0)
		panic("mtx_lock: recursed on non-recursive mutex \"%s\"",
		    m->lock_object.lo_name);
	m->mtx_lock++;
}

void
mtx_unlock(struct mtx *m)
{

	h2u_lock_check(&m->lock_object, "mtx_unlock");
	if (m->mtx_lock == 0)
		panic("mtx_unlock: mutex \"%s\" not owned",
		    m->lock_object.lo_name);
	m->mtx_lock--;
}

void
rw_rlock(struct rwlock *rw)
{

	h2u_lock_check(&rw->lock_object, "rw_rlock");
	if (H2U_X(rw->rw_lock) != 0)
		h2u_wait_forever(&rw->lock_object, "rw_rlock");
	rw->rw_lock++;
}

void
rw_runlock(struct rwlock *rw)
{

	if (H2U_S(rw->rw_lock) == 0)
		panic("rw_runlock: rwlock \"%s\" not read locked",
		    rw->lock_object.lo_name);
	rw->rw_lock--;
}

/* As lockinit() of sys/kern/kern_lock.c, for the flags h2u looks at. */
void
lockinit(struct lock *lk, int pri, const char *wmesg, int timo, int flags)
{

	h2u_lock_init(&lk->lock_object, wmesg,
	    ((flags & LK_CANRECURSE) != 0 ? LO_RECURSABLE : 0) |
	    (flags & LK_NOSHARE));
	lk->lk_lock = 0;
	lk->lk_exslpfail = 0;
	lk->lk_timo = timo;
	lk->lk_pri = pri;
}

void
lockdestroy(struct lock *lk)
{

	h2u_lock_check(&lk->lock_object, "lockdestroy");
	if (lk->lk_lock != 0)
		panic("lockdestroy: lockmgr \"%s\" still held",
		    lk->lock_object.lo_name);
	lk->lock_object.lo_flags &= ~LO_INITIALIZED;
}

/* every holder is curthread: never LK_EXCLOTHER */
int
lockstatus(const struct lock *lk)
{

	if (H2U_X(lk->lk_lock) != 0)
		return (LK_EXCLUSIVE);
	return (H2U_S(lk->lk_lock) != 0 ? LK_SHARED : 0);
}

/*
 * lockmgr(9), for the vnode and buffer locks.  LK_NOWAIT turns a wait into
 * EBUSY as in the kernel; LK_SLEEPFAIL, LK_TIMELOCK and the priorities only
 * matter when the thread sleeps, which it never does here.
 */
int
lockmgr(struct lock *lk, u_int flags, struct mtx *ilk)
{
	struct lock_object *lo = &lk->lock_object;
	uintptr_t x, s;
	int error = 0;

	h2u_lock_check(lo, "lockmgr");
	x = H2U_X(lk->lk_lock);
	s = H2U_S(lk->lk_lock);
	/* as lockmgr_lock_flags(): a lock that cannot be shared */
	if ((flags & LK_TYPE_MASK) == LK_SHARED &&
	    (lo->lo_flags & LK_NOSHARE) != 0)
		flags = (flags & ~LK_TYPE_MASK) | LK_EXCLUSIVE;
	switch (flags & LK_TYPE_MASK) {
	case LK_SHARED:
		if (x != 0) {
			if ((flags & LK_NOWAIT) == 0)
				panic("lockmgr: shared request on \"%s\", "
				    "exclusively held by the same thread",
				    lo->lo_name);
			error = EBUSY;
			break;
		}
		lk->lk_lock++;
		break;
	case LK_EXCLUSIVE:
		if (x != 0 && ((flags & LK_CANRECURSE) != 0 ||
		    (lo->lo_flags & LO_RECURSABLE) != 0)) {
			lk->lk_lock += H2U_XONE;
			break;
		}
		if (x != 0 || s != 0) {
			if ((flags & LK_NOWAIT) == 0) {
				if (x != 0)
					panic("lockmgr: recursing on "
					    "non-recursive lockmgr \"%s\"",
					    lo->lo_name);
				h2u_wait_forever(lo, "lockmgr exclusive");
			}
			error = EBUSY;
			break;
		}
		lk->lk_lock = H2U_XONE;
		break;
	case LK_UPGRADE:
	case LK_TRYUPGRADE:
		if (s == 0)
			panic("lockmgr: upgrade of \"%s\", not share locked",
			    lo->lo_name);
		if (s != 1) {
			if ((flags & LK_TYPE_MASK) == LK_TRYUPGRADE) {
				error = EBUSY;
				break;
			}
			h2u_wait_forever(lo, "lockmgr upgrade");
		}
		lk->lk_lock = H2U_XONE;
		break;
	case LK_DOWNGRADE:
		if (x != 1)
			panic("lockmgr: downgrade of \"%s\", held %lu times "
			    "exclusively", lo->lo_name, (u_long)x);
		lk->lk_lock = 1;
		break;
	case LK_RELEASE:
		if (x != 0)
			lk->lk_lock -= H2U_XONE;
		else if (s != 0)
			lk->lk_lock--;
		else
			panic("lockmgr: release of unlocked \"%s\"",
			    lo->lo_name);
		break;
	case LK_DRAIN:
		if (x != 0 || s != 0)
			h2u_wait_forever(lo, "lockmgr drain");
		lk->lk_lock = H2U_XONE;
		break;
	default:
		panic("lockmgr: unknown request %#x on \"%s\"",
		    flags & LK_TYPE_MASK, lo->lo_name);
	}
	if ((flags & LK_INTERLOCK) != 0)
		mtx_unlock(ilk);
	return (error);
}

/* _lockmgr_disown(): the buffer lock passes to "the kernel"; one thread. */
void
h2u_buf_kernproc(struct buf *bp)
{

	if (H2U_X(bp->b_lock.lk_lock) == 0)
		panic("BUF_KERNPROC: buffer %p not locked", bp);
}

/*
 * Sleeping.  With a timeout the thread wakes up when the time is over:
 * the clock advances and the caller sees EWOULDBLOCK.  Without a timeout
 * only another thread could wake it.
 */
int
tsleep(const void *chan __unused, int pri __unused, const char *wmesg,
    int timo)
{

	if (timo <= 0)
		panic("tsleep \"%s\" without timeout: nobody can wake makefs",
		    wmesg);
	ticks += timo;
	return (EWOULDBLOCK);
}

int
sx_sleep(const void *chan, struct sx *sx, int pri, const char *wmesg,
    int timo)
{
	uintptr_t held;
	int error;

	/* released while asleep and taken back, as the kernel does */
	sx_assert(sx, SA_LOCKED);
	held = sx->sx_lock;
	sx->sx_lock = 0;
	error = tsleep(chan, pri, wmesg, timo);
	if ((pri & PDROP) == 0)
		sx->sx_lock = held;
	return (error);
}

int
h2u_pause(const char *wmesg, int timo)
{

	return (tsleep(NULL, 0, wmesg, timo > 0 ? timo : 1));
}

void
wakeup(const void *chan __unused)
{
}

/*
 * makefs has one thread.  The only kernel thread hammer2 starts is the
 * automatic bulkfree of a read-write volume (hammer2_bulkfree_init()):
 * report success with no thread, so bf_td stays NULL and bulkfree and the
 * wait for it in write(2) stay off; a new image has nothing to free.
 */
int
kthread_add(void (*func)(void *) __unused, void *arg __unused,
    struct proc *p __unused, struct thread **newtdp, int flags __unused,
    int pages __unused, const char *fmt __unused, ...)
{

	if (newtdp != NULL)
		*newtdp = NULL;
	return (0);
}

void
kthread_exit(void)
{

	panic("kthread_exit: makefs starts no kernel thread");
}

/* There is never memory pressure on the pages of a process that has none. */
int
vm_page_count_severe(void)
{

	return (0);
}

/* Credentials and privileges: makefs is root and writes an image. */
int
priv_check(struct thread *td __unused, int priv __unused)
{

	return (0);
}

int
priv_check_cred(struct ucred *cred __unused, int priv __unused)
{

	return (0);
}

int
securelevel_gt(struct ucred *cr __unused, int level __unused)
{

	return (0);
}

bool
groupmember(gid_t gid, const struct ucred *cred)
{
	int i;

	if (gid == cred->cr_gid)
		return (true);
	for (i = 0; i < cred->cr_ngroups; i++)
		if (cred->cr_groups[i] == gid)
			return (true);
	return (false);
}

int
cursig(struct thread *td __unused)
{

	return (0);
}

/* The "user" addresses of makefs are its own. */
int
copyout(const void *kaddr, void *uaddr, size_t len)
{

	memcpy(uaddr, kaddr, len);
	return (0);
}

/* uiomove(9), as in sys/kern/subr_uio.c without the page faults. */
int
uiomove(void *cp, int n, struct uio *uio)
{
	struct iovec *iov;
	size_t cnt;

	KASSERT(uio->uio_rw == UIO_READ || uio->uio_rw == UIO_WRITE,
	    ("uiomove: mode"));
	while (n > 0 && uio->uio_resid) {
		KASSERT(uio->uio_iovcnt > 0, ("uiomove: iovcnt"));
		iov = uio->uio_iov;
		cnt = iov->iov_len;
		if (cnt == 0) {
			uio->uio_iov++;
			uio->uio_iovcnt--;
			continue;
		}
		if (cnt > (size_t)n)
			cnt = n;
		if (uio->uio_rw == UIO_READ)
			memcpy(iov->iov_base, cp, cnt);
		else
			memcpy(cp, iov->iov_base, cnt);
		iov->iov_base = (char *)iov->iov_base + cnt;
		iov->iov_len -= cnt;
		uio->uio_resid -= cnt;
		uio->uio_offset += cnt;
		cp = (char *)cp + cnt;
		n -= cnt;
	}
	return (0);
}

/* uuids: uuidgen(2) asks the running kernel for real version 1 uuids. */
struct uuid *
kern_uuidgen(struct uuid *store, size_t count)
{

	if (uuidgen(store, count) != 0)
		err(1, "uuidgen");
	return (store);
}

/* as sys/kern/kern_uuid.c, on the fields of struct uuid */
int
snprintf_uuid(char *buf, size_t sz, struct uuid *uuid)
{

	return (snprintf(buf, sz, "%08x-%04x-%04x-%02x%02x-"
	    "%02x%02x%02x%02x%02x%02x",
	    uuid->time_low, uuid->time_mid, uuid->time_hi_and_version,
	    uuid->clock_seq_hi_and_reserved, uuid->clock_seq_low,
	    uuid->node[0], uuid->node[1], uuid->node[2],
	    uuid->node[3], uuid->node[4], uuid->node[5]));
}

/* hashinit(9), as sys/kern/subr_hash.c */
void *
hashinit(int elements, struct malloc_type *type, u_long *hashmask)
{
	long hashsize, i;
	LIST_HEAD(generic, generic) *hashtbl;

	KASSERT(elements > 0, ("%s: bad elements", __func__));
	for (hashsize = 1; hashsize <= elements; hashsize <<= 1)
		continue;
	hashsize >>= 1;
	hashtbl = h2u_malloc((u_long)hashsize * sizeof(*hashtbl), type,
	    M_WAITOK);
	for (i = 0; i < hashsize; i++)
		LIST_INIT(&hashtbl[i]);
	*hashmask = hashsize - 1;
	return (hashtbl);
}

void
hashdestroy(void *vhashtbl, struct malloc_type *type, u_long hashmask)
{
	LIST_HEAD(generic, generic) *hashtbl, *hp;

	hashtbl = vhashtbl;
	for (hp = hashtbl; hp <= &hashtbl[hashmask]; hp++)
		KASSERT(LIST_EMPTY(hp), ("%s: hashtbl %p not empty "
		    "(malloc type %s)", __func__, hashtbl, type->ks_shortdesc));
	h2u_free(hashtbl, type);
}

/*
 * taskqueue(9).  The only queue is h2bdq, which takes the writes of the
 * buf daemon (TDP_BUFNEED): makefs has no buf daemon, so nothing is ever
 * queued; were it, the task runs at once in the caller.
 */
struct taskqueue {
	const char	*tq_name;
};

struct taskqueue *
taskqueue_create(const char *name, int mflags,
    taskqueue_enqueue_fn enqueue __unused, void *context __unused)
{
	struct taskqueue *tq;

	tq = h2u_malloc(sizeof(*tq), M_TEMP, mflags | M_ZERO);
	if (tq != NULL)
		tq->tq_name = name;
	return (tq);
}

int
taskqueue_start_threads(struct taskqueue **tqp __unused, int count __unused,
    int pri __unused, const char *name __unused, ...)
{

	return (0);
}

void
taskqueue_thread_enqueue(void *context __unused)
{
}

int
taskqueue_enqueue(struct taskqueue *tq __unused, struct task *task)
{

	task->ta_func(task->ta_context, 1);
	return (0);
}

void
taskqueue_drain(struct taskqueue *tq __unused, struct task *task __unused)
{
}

void
taskqueue_free(struct taskqueue *tq)
{

	h2u_free(tq, M_TEMP);
}
