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
 * h2u_buf.c: the buffer cache and the GEOM consumer of the device, over the
 * file descriptor of the image.
 *
 * The functions follow sys/kern/vfs_bio.c, for one thread and without the
 * VM: a buffer owns its data, and B_CACHE says whether the data are valid,
 * as the valid pages of a VMIO buffer do in the kernel.  Releasing a clean
 * buffer with B_RELBUF or B_INVAL frees it; its data are read again when
 * needed, from the device or from the file system's VOP_STRATEGY.  Dirty
 * buffers are never dropped.  I/O completes before strategy returns, so
 * waiting for a buffer or a bio only checks that it is done.
 *
 * The buffers of a vnode are on the clean and dirty lists of its bufobj,
 * as in the kernel (hammer2 walks bo_dirty).  h2u adds a header in front of
 * each buffer: the link of the lookup hash and the link of the list of the
 * clean, unlocked buffers that can be dropped when the cache is full.
 */

#include <sys/param.h>
#include <sys/systm.h>
#include <sys/bio.h>
#include <sys/buf.h>
#include <sys/bufobj.h>
#include <sys/conf.h>
#include <sys/lock.h>
#include <sys/lockmgr.h>
#include <sys/mount.h>
#include <sys/sx.h>
#include <sys/vnode.h>
#include <geom/geom.h>

#include <err.h>

#include "h2u.h"

struct h2u_bufhdr {
	TAILQ_ENTRY(h2u_bufhdr)	bh_hash;
	TAILQ_ENTRY(h2u_bufhdr)	bh_lru;
	bool			bh_onlru;
	/* struct buf follows */
};
TAILQ_HEAD(h2u_buflist, h2u_bufhdr);
#define	BUF2HDR(bp)	((struct h2u_bufhdr *)(void *)(bp) - 1)
#define	HDR2BUF(bh)	((struct buf *)(void *)((bh) + 1))

#define	H2U_BUFHASH	(1 << 16)
static struct h2u_buflist h2u_bufhash[H2U_BUFHASH];
static struct h2u_buflist h2u_buflru = TAILQ_HEAD_INITIALIZER(h2u_buflru);
static long h2u_lruspace;		/* bytes of the buffers on the lru */
static long h2u_dirtyspace;		/* bytes of the B_DELWRI buffers */
long h2u_maxlruspace = 256L * 1024 * 1024;

/* the kernel's generic buffer operations, as sys/kern/vfs_bio.c names them */
b_write_t	bufwrite;
b_sync_t	bufsync;
b_bdflush_t	bufbdflush;
static b_strategy_t bufstrategy;

struct buf_ops buf_ops_bio = {
	.bop_name =	"buf_ops_bio",
	.bop_write =	bufwrite,
	.bop_strategy =	bufstrategy,
	.bop_sync =	bufsync,
	.bop_bdflush =	bufbdflush,
};

/* As sys/geom/geom_vfs.c: the buffer operations of a device vnode. */
static struct buf_ops __g_vfs_bufops = {
	.bop_name =	"GEOM_VFS",
	.bop_write =	bufwrite,
	.bop_strategy =	h2u_g_vfs_strategy,
	.bop_sync =	bufsync,
	.bop_bdflush =	bufbdflush
};

struct buf_ops *g_vfs_bufops = &__g_vfs_bufops;

static void	h2u_buf_free(struct buf *);

#define	BUF_LOCK(bp, flags)	lockmgr(&(bp)->b_lock, (flags), NULL)
#define	BUF_UNLOCK(bp)		(void)lockmgr(&(bp)->b_lock, LK_RELEASE, NULL)
#define	BUF_LOCKRECURSED(bp)	((bp)->b_lock.lk_lock >= ((uintptr_t)2 << 32))

static bool
vn_isdisk(struct vnode *vp)
{

	return (vp->v_type == VCHR);
}

static struct h2u_buflist *
h2u_bufbucket(struct bufobj *bo, daddr_t lblkno)
{
	uint64_t h;

	h = ((uintptr_t)bo >> 6) * 0x9e3779b97f4a7c15ULL ^
	    (uint64_t)lblkno * 0xc2b2ae3d27d4eb4fULL;
	return (&h2u_bufhash[(h >> 32) & (H2U_BUFHASH - 1)]);
}

static void
h2u_lru_remove(struct buf *bp)
{
	struct h2u_bufhdr *bh = BUF2HDR(bp);

	if (bh->bh_onlru) {
		TAILQ_REMOVE(&h2u_buflru, bh, bh_lru);
		bh->bh_onlru = false;
		h2u_lruspace -= bp->b_bufsize;
	}
}

/* Drop the least recently used clean buffers while the cache is full. */
static void
h2u_lru_trim(void)
{
	struct h2u_bufhdr *bh;
	struct buf *bp;

	while (h2u_lruspace > h2u_maxlruspace &&
	    (bh = TAILQ_FIRST(&h2u_buflru)) != NULL) {
		bp = HDR2BUF(bh);
		if (BUF_LOCK(bp, LK_EXCLUSIVE | LK_NOWAIT) != 0)
			panic("h2u: buffer %p on the lru is locked", bp);
		h2u_lru_remove(bp);
		bp->b_flags |= B_INVAL | B_RELBUF;
		brelse(bp);
	}
}

/* The buffer of bo at lblkno, locked or not. */
struct buf *
gbincore(struct bufobj *bo, daddr_t lblkno)
{
	struct h2u_bufhdr *bh;
	struct buf *bp;

	TAILQ_FOREACH(bh, h2u_bufbucket(bo, lblkno), bh_hash) {
		bp = HDR2BUF(bh);
		if (bp->b_bufobj == bo && bp->b_lblkno == lblkno)
			return (bp);
	}
	return (NULL);
}

/* The list of a bufobj, sorted by logical block as the kernel keeps it. */
static void
h2u_bufv_add(struct bufv *bv, struct buf *bp)
{
	struct buf *n;

	n = TAILQ_LAST(&bv->bv_hd, buflists);
	if (n == NULL || n->b_lblkno < bp->b_lblkno) {
		TAILQ_INSERT_TAIL(&bv->bv_hd, bp, b_bobufs);
	} else {
		TAILQ_FOREACH(n, &bv->bv_hd, b_bobufs)
			if (n->b_lblkno > bp->b_lblkno)
				break;
		KASSERT(n != NULL, ("h2u_bufv_add: lblkno %jd twice",
		    (intmax_t)bp->b_lblkno));
		TAILQ_INSERT_BEFORE(n, bp, b_bobufs);
	}
	bv->bv_cnt++;
}

static void
h2u_bufv_remove(struct buf *bp)
{
	struct bufobj *bo = bp->b_bufobj;
	struct bufv *bv;

	if ((bp->b_xflags & BX_VNDIRTY) != 0)
		bv = &bo->bo_dirty;
	else if ((bp->b_xflags & BX_VNCLEAN) != 0)
		bv = &bo->bo_clean;
	else
		panic("h2u_bufv_remove: buffer %p on no list", bp);
	TAILQ_REMOVE(&bv->bv_hd, bp, b_bobufs);
	bv->bv_cnt--;
	bp->b_xflags &= ~(BX_VNDIRTY | BX_VNCLEAN);
}

/* bgetvp(): the buffer becomes one of vp's clean buffers. */
static void
bgetvp(struct vnode *vp, struct buf *bp)
{
	struct bufobj *bo = &vp->v_bufobj;

	KASSERT(bp->b_vp == NULL, ("bgetvp: not free"));
	bp->b_vp = vp;
	bp->b_bufobj = bo;
	vp->v_holdcnt++;
	bp->b_xflags |= BX_VNCLEAN;
	h2u_bufv_add(&bo->bo_clean, bp);
	TAILQ_INSERT_HEAD(h2u_bufbucket(bo, bp->b_lblkno), BUF2HDR(bp),
	    bh_hash);
}

/* brelvp(): the buffer leaves its vnode. */
static void
brelvp(struct buf *bp)
{
	struct vnode *vp = bp->b_vp;

	KASSERT(vp != NULL, ("brelvp: NULL"));
	h2u_lru_remove(bp);
	h2u_bufv_remove(bp);
	TAILQ_REMOVE(h2u_bufbucket(bp->b_bufobj, bp->b_lblkno), BUF2HDR(bp),
	    bh_hash);
	bp->b_vp = NULL;
	bp->b_bufobj = NULL;
	vp->v_holdcnt--;
}

/* reassignbuf(): move to the clean or dirty list by B_DELWRI. */
static void
reassignbuf(struct buf *bp)
{
	struct bufobj *bo = bp->b_bufobj;

	h2u_bufv_remove(bp);
	if ((bp->b_flags & B_DELWRI) != 0) {
		bp->b_xflags |= BX_VNDIRTY;
		h2u_bufv_add(&bo->bo_dirty, bp);
	} else {
		bp->b_xflags |= BX_VNCLEAN;
		h2u_bufv_add(&bo->bo_clean, bp);
	}
}

static void
bdirty(struct buf *bp)
{

	KASSERT(bp->b_bufobj != NULL, ("No b_bufobj %p", bp));
	bp->b_flags &= ~(B_RELBUF);
	bp->b_iocmd = BIO_WRITE;
	if ((bp->b_flags & B_DELWRI) == 0) {
		bp->b_flags |= B_DELWRI;
		reassignbuf(bp);
		h2u_dirtyspace += bp->b_bufsize;
	}
}

static void
bundirty(struct buf *bp)
{

	if ((bp->b_flags & B_DELWRI) != 0) {
		bp->b_flags &= ~B_DELWRI;
		reassignbuf(bp);
		h2u_dirtyspace -= bp->b_bufsize;
	}
	bp->b_flags &= ~B_DEFERRED;
}

/* binsfree(): back to the cache, unlocked; clean ones can be dropped. */
static void
binsfree(struct buf *bp)
{
	struct h2u_bufhdr *bh = BUF2HDR(bp);

	if ((bp->b_flags & B_DELWRI) == 0 && (bp->b_xflags & BX_VNDIRTY))
		panic("binsfree: not dirty");
	if ((bp->b_flags & B_DELWRI) == 0 && !bh->bh_onlru) {
		TAILQ_INSERT_TAIL(&h2u_buflru, bh, bh_lru);
		bh->bh_onlru = true;
		h2u_lruspace += bp->b_bufsize;
	}
	BUF_UNLOCK(bp);
}

static struct buf *
h2u_buf_alloc(int size)
{
	struct h2u_bufhdr *bh;
	struct buf *bp;

	bh = h2u_malloc(sizeof(*bh) + sizeof(*bp), M_TEMP, M_WAITOK | M_ZERO);
	bp = HDR2BUF(bh);
	lockinit(&bp->b_lock, PRIBIO + 4, "bufwait", 0, 0);
	BUF_LOCK(bp, LK_EXCLUSIVE);
	/* zeroed: no garbage of makefs may reach the image */
	bp->b_data = h2u_malloc(size, M_TEMP, M_WAITOK | M_ZERO);
	bp->b_kvabase = bp->b_data;
	bp->b_kvasize = size;
	bp->b_bufsize = size;
	bp->b_bcount = size;
	bp->b_rcred = NOCRED;
	bp->b_wcred = NOCRED;
	LIST_INIT(&bp->b_dep);
	return (bp);
}

/* buf_free(): the buffer is locked and belongs to no vnode. */
static void
h2u_buf_free(struct buf *bp)
{

	KASSERT(bp->b_vp == NULL, ("h2u_buf_free: buffer %p has a vnode", bp));
	BUF_UNLOCK(bp);
	lockdestroy(&bp->b_lock);
	h2u_free(bp->b_data, M_TEMP);
	h2u_free(BUF2HDR(bp), M_TEMP);
}

/* As getblkx() of sys/kern/vfs_bio.c. */
struct buf *
getblk(struct vnode *vp, daddr_t blkno, int size, int slpflag __unused,
    int slptimeo __unused, int flags)
{
	struct bufobj *bo = &vp->v_bufobj;
	struct buf *bp;
	int bsize;

	if (size > (int)maxphys)
		panic("getblk: size(%d) > maxphys(%lu)", size, maxphys);
loop:
	bp = gbincore(bo, blkno);
	if (bp != NULL) {
		if (BUF_LOCK(bp, LK_EXCLUSIVE |
		    ((flags & GB_LOCK_NOWAIT) != 0 ? LK_NOWAIT : 0)) != 0)
			return (NULL);
		h2u_lru_remove(bp);
		if ((bp->b_flags & B_INVAL) != 0)
			bp->b_flags &= ~B_CACHE;
		if (bp->b_bcount != size) {
			if ((bp->b_flags & B_DELWRI) != 0) {
				bp->b_flags |= B_NOCACHE;
				bwrite(bp);
			} else {
				bp->b_flags |= B_RELBUF;
				brelse(bp);
			}
			goto loop;
		}
		if ((bp->b_flags & (B_CACHE | B_DELWRI)) == B_DELWRI) {
			bp->b_flags |= B_NOCACHE;
			bwrite(bp);
			goto loop;
		}
		bp->b_flags &= ~B_DONE;
		return (bp);
	}
	if ((flags & GB_NOCREAT) != 0)
		return (NULL);
	h2u_lru_trim();

	bsize = vn_isdisk(vp) ? DEV_BSIZE : bo->bo_bsize;
	KASSERT(bsize != 0, ("bsize == 0, check bo->bo_bsize"));
	bp = h2u_buf_alloc(size);
	bp->b_blkno = bp->b_lblkno = blkno;
	bp->b_offset = (off_t)blkno * bsize;
	bgetvp(vp, bp);
	return (bp);
}

static void
bstrategy(struct buf *bp)
{

	bp->b_bufobj->bo_ops->bop_strategy(bp->b_bufobj, bp);
}

/* The I/O is over before strategy returns: there is nothing to wait for. */
static int
bufwait(struct buf *bp)
{

	if ((bp->b_flags & B_DONE) == 0)
		panic("bufwait: buffer %p not done after its strategy", bp);
	if ((bp->b_flags & B_EINTR) != 0) {
		bp->b_flags &= ~B_EINTR;
		return (EINTR);
	}
	if ((bp->b_ioflags & BIO_ERROR) != 0)
		return (bp->b_error != 0 ? bp->b_error : EIO);
	return (0);
}

/* As breadn_flags() of sys/kern/vfs_bio.c, without read-ahead. */
int
breadn_flags(struct vnode *vp, daddr_t blkno, daddr_t dblkno, int size,
    daddr_t *rablkno __unused, int *rabsize __unused, int cnt __unused,
    struct ucred *cred __unused, int flags,
    void (*ckhashfunc)(struct buf *) __unused, struct buf **bpp)
{
	struct buf *bp;
	int rv;

	KASSERT((flags & GB_CKHASH) == 0, ("breadn_flags: GB_CKHASH"));
	bp = getblk(vp, blkno, size, 0, 0, flags);
	if (bp == NULL) {
		*bpp = NULL;
		return ((flags & GB_NOCREAT) != 0 ? EEXIST : EBUSY);
	}
	*bpp = bp;
	if ((bp->b_flags & B_CACHE) != 0)
		return (0);
	if (bp->b_lblkno == bp->b_blkno)
		bp->b_blkno = dblkno;
	bp->b_iocmd = BIO_READ;
	bp->b_flags &= ~B_INVAL;
	bp->b_ioflags &= ~(BIO_ERROR | BIO_EXTERR);
	bp->b_iooffset = dbtob(bp->b_blkno);
	bstrategy(bp);
	rv = bufwait(bp);
	if (rv != 0) {
		brelse(bp);
		*bpp = NULL;
	}
	return (rv);
}

/* cluster_read(9) reads the one buffer asked for. */
int
cluster_read(struct vnode *vp, u_quad_t filesize __unused, daddr_t lblkno,
    long size, struct ucred *cred, long totread __unused,
    int seqcount __unused, int gbflags, struct buf **bpp)
{

	return (breadn_flags(vp, lblkno, lblkno, size, NULL, NULL, 0, cred,
	    gbflags, NULL, bpp));
}

/* As bufwrite() of sys/kern/vfs_bio.c. */
int
bufwrite(struct buf *bp)
{
	int oldflags;

	if ((bp->b_bufobj->bo_flag & BO_DEAD) != 0) {
		bp->b_flags |= B_INVAL | B_RELBUF;
		bp->b_flags &= ~B_CACHE;
		brelse(bp);
		return (ENXIO);
	}
	if ((bp->b_flags & B_INVAL) != 0) {
		brelse(bp);
		return (0);
	}
	oldflags = bp->b_flags;
	bp->b_bufobj->bo_numoutput++;
	bundirty(bp);
	bp->b_flags &= ~B_DONE;
	bp->b_ioflags &= ~(BIO_ERROR | BIO_EXTERR);
	bp->b_flags |= B_CACHE;
	bp->b_iocmd = BIO_WRITE;
	if ((oldflags & B_ASYNC) != 0)
		BUF_KERNPROC(bp);
	bp->b_iooffset = dbtob(bp->b_blkno);
	bstrategy(bp);
	if ((oldflags & B_ASYNC) == 0) {
		int retval = bufwait(bp);
		brelse(bp);
		return (retval);
	}
	return (0);
}

/* In the kernel an inline over the buffer operations of the bufobj. */
int
bwrite(struct buf *bp)
{

	KASSERT(bp->b_bufobj != NULL && bp->b_bufobj->bo_ops != NULL,
	    ("bwrite: no bufobj bp=%p", bp));
	return (bp->b_bufobj->bo_ops->bop_write(bp));
}

void
bawrite(struct buf *bp)
{

	bp->b_flags |= B_ASYNC;
	(void)bwrite(bp);
}

/* As bdwrite() of sys/kern/vfs_bio.c; the buf daemon's share is makefs'. */
void
bdwrite(struct buf *bp)
{
	struct vnode *vp = bp->b_vp;

	KASSERT(bp->b_bufobj != NULL, ("No b_bufobj %p", bp));
	KASSERT((bp->b_flags & B_BARRIER) == 0,
	    ("Barrier request in delayed write %p", bp));
	if ((bp->b_flags & B_INVAL) != 0) {
		brelse(bp);
		return;
	}
	bdirty(bp);
	bp->b_flags |= B_CACHE;
	if (vp->v_type != VCHR && bp->b_lblkno == bp->b_blkno)
		VOP_BMAP(vp, bp->b_lblkno, NULL, &bp->b_blkno, NULL, NULL);
	bqrelse(bp);
}

/*
 * cluster_write(9): h2u does not gather buffers into clusters; the buffer
 * is written now, as when a cluster is complete.
 */
void
cluster_write(struct vnode *vp __unused, struct vn_clusterw *vnc __unused,
    struct buf *bp, u_quad_t filesize __unused, int seqcount __unused,
    int gbflags __unused)
{

	bp->b_flags &= ~B_CLUSTEROK;
	bawrite(bp);
}

void
cluster_init_vn(struct vn_clusterw *vnc)
{

	memset(vnc, 0, sizeof(*vnc));
}

/* As brelse() of sys/kern/vfs_bio.c, for buffers that own their data. */
void
brelse(struct buf *bp)
{

	if (bp == NULL)
		return;
	KASSERT(!(bp->b_flags & (B_CLUSTER | B_PAGING)),
	    ("brelse: inappropriate B_PAGING or B_CLUSTER bp %p", bp));
	if (BUF_LOCKRECURSED(bp)) {
		BUF_UNLOCK(bp);
		return;
	}
	bp->b_flags &= ~B_IOSTARTED;
	if (bp->b_iocmd == BIO_WRITE && (bp->b_ioflags & BIO_ERROR) &&
	    (bp->b_flags & B_INVALONERR)) {
		bp->b_flags |= B_INVAL | B_RELBUF | B_NOCACHE;
		bp->b_flags &= ~(B_ASYNC | B_CACHE);
	}
	if (bp->b_iocmd == BIO_WRITE && (bp->b_ioflags & BIO_ERROR) &&
	    bp->b_error != ENXIO && !(bp->b_flags & B_INVAL)) {
		/* a failed write keeps its data, dirty */
		bp->b_ioflags &= ~BIO_ERROR;
		bdirty(bp);
	} else if ((bp->b_flags & (B_NOCACHE | B_INVAL)) ||
	    (bp->b_ioflags & BIO_ERROR) || bp->b_bufsize <= 0) {
		bp->b_flags |= B_INVAL;
		if ((bp->b_flags & B_DELWRI) != 0)
			bundirty(bp);
		bp->b_flags &= ~(B_DELWRI | B_CACHE);
	}
	if ((bp->b_flags & B_DELWRI) != 0)
		bp->b_flags &= ~B_RELBUF;
	if ((bp->b_flags & (B_INVAL | B_NOCACHE | B_RELBUF)) != 0 ||
	    (bp->b_ioflags & BIO_ERROR) != 0 ||
	    (bp->b_flags & (B_DELWRI | B_NOREUSE)) == B_NOREUSE) {
		/* the kernel frees the pages: here the data go with the buffer */
		if ((bp->b_flags & B_DELWRI) != 0)
			bundirty(bp);
		if (bp->b_vp != NULL)
			brelvp(bp);
		h2u_buf_free(bp);
		return;
	}
	bp->b_flags &= ~(B_ASYNC | B_NOCACHE | B_RELBUF | B_DIRECT);
	bp->b_xflags &= ~(BX_CVTENXIO);
	binsfree(bp);
}

/* As bqrelse() of sys/kern/vfs_bio.c. */
void
bqrelse(struct buf *bp)
{

	KASSERT(!(bp->b_flags & (B_CLUSTER | B_PAGING)),
	    ("bqrelse: inappropriate B_PAGING or B_CLUSTER bp %p", bp));
	if (BUF_LOCKRECURSED(bp)) {
		BUF_UNLOCK(bp);
		return;
	}
	bp->b_flags &= ~(B_ASYNC | B_NOCACHE | B_AGE | B_RELBUF);
	bp->b_xflags &= ~(BX_CVTENXIO);
	bp->b_flags &= ~B_IOSTARTED;
	if ((bp->b_flags & B_DELWRI) == 0) {
		if ((bp->b_xflags & BX_VNDIRTY) != 0)
			panic("bqrelse: not dirty");
		if ((bp->b_flags & B_NOREUSE) != 0) {
			brelse(bp);
			return;
		}
	}
	binsfree(bp);
}

/* As b_io_dismiss() of sys/kern/vfs_bio.c. */
static void
b_io_dismiss(struct buf *bp, int ioflag, bool release)
{

	if ((ioflag & IO_DIRECT) != 0)
		bp->b_flags |= B_DIRECT;
	if ((ioflag & IO_EXT) != 0)
		bp->b_xflags |= BX_ALTDATA;
	if ((ioflag & (IO_VMIO | IO_DIRECT)) != 0 && LIST_EMPTY(&bp->b_dep)) {
		bp->b_flags |= B_RELBUF;
		if ((ioflag & IO_NOREUSE) != 0)
			bp->b_flags |= B_NOREUSE;
		if (release)
			brelse(bp);
	} else if (release)
		bqrelse(bp);
}

void
vfs_bio_brelse(struct buf *bp, int ioflag)
{

	b_io_dismiss(bp, ioflag, true);
}

void
vfs_bio_set_flags(struct buf *bp, int ioflag)
{

	b_io_dismiss(bp, ioflag, false);
}

/* vfs_bio_clrbuf(9): zero the buffer, which becomes valid. */
void
vfs_bio_clrbuf(struct buf *bp)
{

	memset(bp->b_data, 0, bp->b_bufsize);
	bp->b_flags |= B_CACHE;
	bp->b_ioflags &= ~BIO_ERROR;
	bp->b_resid = 0;
}

/* As bufdone() of sys/kern/vfs_bio.c. */
void
bufdone(struct buf *bp)
{
	struct bufobj *dropobj = NULL;
	void (*biodone)(struct buf *);

	KASSERT(!(bp->b_flags & B_DONE), ("biodone: bp %p already done", bp));
	if (bp->b_iocmd == BIO_WRITE)
		dropobj = bp->b_bufobj;
	if (bp->b_iodone != NULL) {
		biodone = bp->b_iodone;
		bp->b_iodone = NULL;
		(*biodone)(bp);
		if (dropobj != NULL)
			dropobj->bo_numoutput--;
		return;
	}
	/* as for a VMIO buffer: a good read makes the data valid */
	if (bp->b_iocmd == BIO_READ && !(bp->b_flags & (B_INVAL | B_NOCACHE)) &&
	    !(bp->b_ioflags & BIO_ERROR))
		bp->b_flags |= B_CACHE;
	if ((bp->b_flags & B_ASYNC) != 0) {
		bp->b_flags |= B_DONE;
		if ((bp->b_flags & (B_NOCACHE | B_INVAL | B_RELBUF)) ||
		    (bp->b_ioflags & BIO_ERROR))
			brelse(bp);
		else
			bqrelse(bp);
	} else
		bp->b_flags |= B_DONE;
	if (dropobj != NULL)
		dropobj->bo_numoutput--;
}

/* As bufstrategy() of sys/kern/vfs_bio.c. */
static void
bufstrategy(struct bufobj *bo, struct buf *bp)
{
	struct vnode *vp = bp->b_vp;
	int i __diagused;

	KASSERT(vp == bo->bo_private, ("Inconsistent vnode bufstrategy"));
	KASSERT(!vn_isdisk(vp),
	    ("Wrong vnode in bufstrategy(bp=%p, vp=%p)", bp, vp));
	i = VOP_STRATEGY(vp, bp);
	KASSERT(i == 0, ("VOP_STRATEGY failed bp=%p vp=%p", bp, bp->b_vp));
}

/* As bufsync() of sys/kern/vfs_bio.c. */
int
bufsync(struct bufobj *bo, int waitfor)
{

	return (VOP_FSYNC(bo2vnode(bo), waitfor, curthread));
}

/* bufbdflush(): the buf daemon's limit on dirty buffers; makefs flushes. */
void
bufbdflush(struct bufobj *bo __unused, struct buf *bp __unused)
{
}

int
buf_dirty_count_severe(void)
{

	return (0);
}

int
buf_domain_count(void)
{

	return (1);
}

void
runningbufwakeup(struct buf *bp __unused)
{
}

/*
 * As vn_fsync_buf() of sys/kern/vfs_subr.c: write every dirty buffer of
 * the vnode, again while writing makes new ones, a bounded number of times.
 */
int
vn_fsync_buf(struct vnode *vp, int waitfor)
{
	struct bufobj *bo = &vp->v_bufobj;
	struct buf *bp, *nbp;
	int maxretry = 1000;

loop1:
	TAILQ_FOREACH(bp, &bo->bo_dirty.bv_hd, b_bobufs) {
		bp->b_vflags &= ~BV_SCANNED;
		bp->b_error = 0;
	}
loop2:
	TAILQ_FOREACH_SAFE(bp, &bo->bo_dirty.bv_hd, b_bobufs, nbp) {
		if ((bp->b_vflags & BV_SCANNED) != 0)
			continue;
		bp->b_vflags |= BV_SCANNED;
		if (BUF_LOCK(bp, LK_EXCLUSIVE | LK_NOWAIT) != 0) {
			if (waitfor != MNT_WAIT)
				continue;
			panic("vn_fsync_buf: buffer %p locked by makefs", bp);
		}
		h2u_lru_remove(bp);
		if ((bp->b_flags & B_DELWRI) == 0)
			panic("fsync: not dirty");
		bawrite(bp);
		goto loop2;
	}
	if (waitfor == MNT_WAIT && bo->bo_dirty.bv_cnt > 0) {
		if (maxretry-- > 0)
			goto loop1;
		vn_printf(vp, "fsync: giving up on dirty (error = %d) ", EAGAIN);
		return (EAGAIN);
	}
	return (0);
}

int
vop_stdfsync(struct vop_fsync_args *ap)
{

	return (vn_fsync_buf(ap->a_vp, ap->a_waitfor));
}

int
vop_stdfdatasync_buf(struct vop_fdatasync_args *ap)
{

	return (vn_fsync_buf(ap->a_vp, MNT_WAIT));
}

/*
 * vinvalbuf(): write the dirty buffers (V_SAVE) and drop them all, as
 * vgone() needs before VOP_RECLAIM.
 */
int
h2u_vinvalbuf(struct vnode *vp, int flags)
{
	struct bufobj *bo = &vp->v_bufobj;
	struct buf *bp;
	int error;

	if ((flags & V_SAVE) != 0 && bo->bo_dirty.bv_cnt > 0) {
		error = VOP_FSYNC(vp, MNT_WAIT, curthread);
		if (error != 0)
			return (error);
		if (bo->bo_dirty.bv_cnt > 0)
			panic("vinvalbuf: dirty bufs");
	}
	while ((bp = TAILQ_FIRST(&bo->bo_clean.bv_hd)) != NULL ||
	    (bp = TAILQ_FIRST(&bo->bo_dirty.bv_hd)) != NULL) {
		if (BUF_LOCK(bp, LK_EXCLUSIVE | LK_NOWAIT) != 0)
			panic("vinvalbuf: buffer %p locked by makefs", bp);
		h2u_lru_remove(bp);
		bp->b_flags |= B_INVAL | B_RELBUF;
		bp->b_flags &= ~B_ASYNC;
		brelse(bp);
	}
	return (0);
}

/*
 * As vtruncbuf() of sys/kern/vfs_subr.c: the buffers past the new end of
 * the file go away; the data of the last block stay.
 */
int
vtruncbuf(struct vnode *vp, off_t length, int blksize)
{
	struct bufobj *bo = &vp->v_bufobj;
	struct buf *bp, *nbp;
	daddr_t trunclbn;

	ASSERT_VOP_LOCKED(vp, "vtruncbuf");
	trunclbn = howmany(length, blksize);
restart:
	TAILQ_FOREACH_SAFE(bp, &bo->bo_clean.bv_hd, b_bobufs, nbp) {
		if (bp->b_lblkno < trunclbn)
			continue;
		if (BUF_LOCK(bp, LK_EXCLUSIVE | LK_NOWAIT) != 0)
			panic("vtruncbuf: buffer %p locked by makefs", bp);
		h2u_lru_remove(bp);
		bp->b_flags |= B_INVAL | B_RELBUF;
		bp->b_flags &= ~B_ASYNC;
		brelse(bp);
		goto restart;
	}
	TAILQ_FOREACH_SAFE(bp, &bo->bo_dirty.bv_hd, b_bobufs, nbp) {
		if (bp->b_lblkno < trunclbn)
			continue;
		if (BUF_LOCK(bp, LK_EXCLUSIVE | LK_NOWAIT) != 0)
			panic("vtruncbuf: buffer %p locked by makefs", bp);
		bp->b_flags |= B_INVAL | B_RELBUF;
		bp->b_flags &= ~B_ASYNC;
		brelse(bp);
		goto restart;
	}
	vnode_pager_setsize(vp, length);
	return (0);
}

/*
 * GEOM.  The device is the image: a provider over its file descriptor, and
 * a consumer for the one file system that opens it.  Requests are done
 * with pread(2)/pwrite(2)/fsync(2) before g_io_request() returns.
 */
struct h2u_dev {
	int		hd_fd;
};

/* The topology lock, an sx in the kernel. */
static struct sx topology_lock;

void
g_topology_lock(void)
{

	if ((topology_lock.lock_object.lo_flags & LO_INITIALIZED) == 0)
		sx_init(&topology_lock, "GEOM topology");
	sx_xlock(&topology_lock);
}

void
g_topology_unlock(void)
{

	sx_xunlock(&topology_lock);
}

struct g_provider *
h2u_g_provider(const char *name, int fd, off_t mediasize, u_int sectorsize)
{
	struct g_provider *pp;
	struct h2u_dev *hd;

	hd = h2u_malloc(sizeof(*hd), M_TEMP, M_WAITOK | M_ZERO);
	hd->hd_fd = fd;
	pp = h2u_malloc(sizeof(*pp), M_TEMP, M_WAITOK | M_ZERO);
	pp->name = h2u_strdup(name, M_TEMP);
	pp->mediasize = mediasize;
	pp->sectorsize = sectorsize;
	pp->private = hd;
	return (pp);
}

/* As g_vfs_open() of sys/geom/geom_vfs.c, on the provider of the vnode. */
int
g_vfs_open(struct vnode *vp, struct g_consumer **cpp, const char *fsname
    __unused, int wr)
{
	struct g_provider *pp;
	struct g_consumer *cp;
	struct bufobj *bo;

	if (vp->v_type != VCHR || vp->v_rdev == NULL)
		return (ENXIO);
	pp = vp->v_rdev->si_drv1;
	if (pp == NULL)
		return (ENXIO);
	bo = &vp->v_bufobj;
	if (bo->bo_private != vp)
		return (EBUSY);
	cp = h2u_malloc(sizeof(*cp), M_TEMP, M_WAITOK | M_ZERO);
	cp->provider = pp;
	cp->acr = 1;
	cp->acw = wr;
	cp->ace = wr;
	pp->acr++;
	pp->acw += wr;
	pp->ace += wr;
	cp->private = vp;
	bo->bo_ops = g_vfs_bufops;
	bo->bo_private = cp;
	bo->bo_bsize = pp->sectorsize;
	*cpp = cp;
	return (0);
}

void
g_vfs_close(struct g_consumer *cp)
{
	struct vnode *vp = cp->private;
	struct bufobj *bo = &vp->v_bufobj;
	struct g_provider *pp = cp->provider;

	/* as the kernel: write what is dirty, drop the rest */
	(void)h2u_vinvalbuf(vp, V_SAVE);
	bo->bo_private = vp;
	bo->bo_ops = &buf_ops_bio;
	pp->acr -= cp->acr;
	pp->acw -= cp->acw;
	pp->ace -= cp->ace;
	h2u_free(cp, M_TEMP);
}

int
g_access(struct g_consumer *cp, int dcr, int dcw, int dce)
{
	struct g_provider *pp = cp->provider;

	if (cp->acr + dcr < 0 || cp->acw + dcw < 0 || cp->ace + dce < 0)
		panic("g_access: negative count on %s", pp->name);
	cp->acr += dcr;
	cp->acw += dcw;
	cp->ace += dce;
	pp->acr += dcr;
	pp->acw += dcw;
	pp->ace += dce;
	return (0);
}

struct bio *
g_alloc_bio(void)
{

	return (h2u_malloc(sizeof(struct bio), M_TEMP, M_WAITOK | M_ZERO));
}

void
g_destroy_bio(struct bio *bp)
{

	h2u_free(bp, M_TEMP);
}

/* As biodone(9). */
static void
biodone(struct bio *bp)
{
	void (*done)(struct bio *);

	if (bp->bio_error != 0)
		bp->bio_flags |= BIO_ERROR;
	done = bp->bio_done;
	if (done == NULL)
		bp->bio_flags |= BIO_DONE;
	else
		done(bp);
}

/* The request, done at once; as g_io_check() a read past the end is short. */
void
g_io_request(struct bio *bp, struct g_consumer *cp)
{
	struct g_provider *pp = cp->provider;
	struct h2u_dev *hd = pp->private;
	off_t len;
	ssize_t n;

	bp->bio_from = cp;
	bp->bio_to = pp;
	bp->bio_error = 0;
	bp->bio_completed = 0;
	switch (bp->bio_cmd) {
	case BIO_READ:
	case BIO_WRITE:
		if (bp->bio_offset < 0 || bp->bio_offset > pp->mediasize ||
		    bp->bio_offset % pp->sectorsize != 0 ||
		    bp->bio_length % pp->sectorsize != 0) {
			bp->bio_error = EIO;
			break;
		}
		len = MIN(bp->bio_length, pp->mediasize - bp->bio_offset);
		if (bp->bio_cmd == BIO_READ)
			n = pread(hd->hd_fd, bp->bio_data, len, bp->bio_offset);
		else {
			if (cp->acw == 0)
				panic("g_io_request: write to %s open for "
				    "reading", pp->name);
			n = pwrite(hd->hd_fd, bp->bio_data, len,
			    bp->bio_offset);
		}
		if (n < 0)
			bp->bio_error = errno;
		else if (n != len)
			bp->bio_error = EIO;
		else
			bp->bio_completed = len;
		break;
	case BIO_FLUSH:
		if (fsync(hd->hd_fd) != 0)
			bp->bio_error = errno;
		break;
	default:
		bp->bio_error = EOPNOTSUPP;
		break;
	}
	bp->bio_resid = bp->bio_length - bp->bio_completed;
	biodone(bp);
}

/* As biowait(9): the bio is done before g_io_request() returns. */
int
biowait(struct bio *bp, const char *wmesg)
{

	if ((bp->bio_flags & BIO_DONE) == 0)
		panic("biowait \"%s\": bio %p not done", wmesg, bp);
	if (bp->bio_error != 0)
		return (bp->bio_error);
	if ((bp->bio_flags & BIO_ERROR) == 0)
		return (0);
	return (EIO);
}

/* As g_vfs_strategy() and g_vfs_done() of sys/geom/geom_vfs.c. */
void
h2u_g_vfs_strategy(struct bufobj *bo, struct buf *bp)
{
	struct g_consumer *cp = bo->bo_private;
	struct bio bip;

	KASSERT(cp->provider != NULL, ("g_vfs_strategy: no provider"));
	memset(&bip, 0, sizeof(bip));
	bip.bio_cmd = bp->b_iocmd;
	bip.bio_offset = bp->b_iooffset;
	bip.bio_length = bp->b_bcount;
	bip.bio_data = bp->b_data;
	g_io_request(&bip, cp);
	if (bip.bio_error != 0) {
		bp->b_ioflags |= BIO_ERROR;
		bp->b_error = bip.bio_error;
	}
	bp->b_resid = bp->b_bcount - bip.bio_completed;
	bufdone(bp);
}

/* The buffers of makefs, for its own checks. */
void
h2u_buf_stats(long *lru, long *dirty)
{

	*lru = h2u_lruspace;
	*dirty = h2u_dirtyspace;
}
