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
 * h2u_vfs.c: the VFS around sys/fs/hammer2 for makefs: the default vnode
 * operations, the life of vnodes, the vnode hash, the mount and namei(9)
 * of the image.  The functions follow sys/kern/vfs_subr.c, vfs_mount.c
 * and vfs_default.c for one thread; those that stand on their own are
 * copied from the kernel into h2u_kfuncs.c by h2u_genfuncs.sh.
 *
 * Vnodes stay with their mount until vflush() at unmount, as in a kernel
 * that never runs short of vnodes; VOP_INACTIVE runs at the last use.
 */

#include <sys/param.h>
#include <sys/systm.h>
#include <sys/bio.h>
#include <sys/buf.h>
#include <sys/conf.h>
#include <sys/fcntl.h>
#include <sys/linker_set.h>
#include <sys/lock.h>
#include <sys/lockmgr.h>
#include <sys/mount.h>
#include <sys/namei.h>
#include <sys/proc.h>
#include <sys/time.h>
#include <sys/vnode.h>
#include <geom/geom.h>

#include <err.h>
#include <time.h>

#include "h2u.h"

/* vop_stdlock(), vop_stdunlock(), vop_stdislocked() */
static int
h2u_vop_stdlock(struct vop_lock1_args *ap)
{
	struct vnode *vp = ap->a_vp;

	return (lockmgr(vp->v_vnlock, ap->a_flags, &vp->v_interlock));
}

static int
h2u_vop_stdunlock(struct vop_unlock_args *ap)
{

	return (lockmgr(ap->a_vp->v_vnlock, LK_RELEASE, NULL));
}

static int
h2u_vop_stdislocked(struct vop_islocked_args *ap)
{

	return (lockstatus(ap->a_vp->v_vnlock));
}

static int
h2u_vop_stdneed_inactive(struct vop_need_inactive_args *ap __unused)
{

	return (1);
}

/* vop_nolookup(), vop_nostrategy() */
static int
h2u_vop_nolookup(struct vop_lookup_args *ap)
{

	*ap->a_vpp = NULL;
	return (ENOTDIR);
}

static int
h2u_vop_nostrategy(struct vop_strategy_args *ap)
{

	printf("No strategy for buffer at %p\n", ap->a_bp);
	vn_printf(ap->a_vp, "vnode ");
	ap->a_bp->b_ioflags |= BIO_ERROR;
	ap->a_bp->b_error = EOPNOTSUPP;
	bufdone(ap->a_bp);
	return (EOPNOTSUPP);
}

/* vop_stdadd_writecount() */
static int
h2u_vop_stdadd_writecount(struct vop_add_writecount_args *ap)
{
	struct vnode *vp = ap->a_vp;

	vp->v_writecount += ap->a_inc;
	return (0);
}

/*
 * The operations a vnode inherits when its file system does not have
 * them, those of the kernel's default_vnodeops that makefs can reach.
 */
struct vop_vector default_vnodeops = {
	.vop_default =		NULL,
	.vop_bypass =		VOP_EOPNOTSUPP,

	.vop_add_writecount =	h2u_vop_stdadd_writecount,
	.vop_close =		VOP_NULL,
	.vop_fsync =		VOP_NULL,
	.vop_inactive =		VOP_NULL,
	.vop_need_inactive =	h2u_vop_stdneed_inactive,
	.vop_islocked =		h2u_vop_stdislocked,
	.vop_lock1 =		h2u_vop_stdlock,
	.vop_lookup =		h2u_vop_nolookup,
	.vop_open =		VOP_NULL,
	.vop_pathconf =		VOP_EINVAL,
	.vop_readlink =		VOP_EINVAL,
	.vop_revoke =		VOP_PANIC,
	.vop_strategy =		h2u_vop_nostrategy,
	.vop_unlock =		h2u_vop_stdunlock,
};
VFS_VOP_VECTOR_REGISTER(default_vnodeops);

/* FIFOs are created by makefs, never opened. */
struct vop_vector fifo_specops = {
	.vop_default =		&default_vnodeops,
	.vop_create =		VOP_PANIC,
	.vop_link =		VOP_PANIC,
	.vop_mkdir =		VOP_PANIC,
	.vop_mknod =		VOP_PANIC,
	.vop_open =		VOP_PANIC,
	.vop_read =		VOP_PANIC,
	.vop_write =		VOP_PANIC,
};
VFS_VOP_VECTOR_REGISTER(fifo_specops);

int
fifo_printinfo(struct vnode *vp __unused)
{

	return (0);
}

/*
 * The vnodes vgone() leaves behind, as sys/fs/deadfs/dead_vnops.c: no
 * bypass, so that lock, unlock and islocked stay the default ones.
 */
static struct vop_vector dead_vnodeops = {
	.vop_default =		&default_vnodeops,
	.vop_access =		VOP_EBADF,
	.vop_advlock =		VOP_EBADF,
	.vop_bmap =		VOP_EBADF,
	.vop_close =		VOP_NULL,
	.vop_create =		VOP_PANIC,
	.vop_getattr =		VOP_EBADF,
	.vop_inactive =		VOP_NULL,
	.vop_ioctl =		VOP_EBADF,
	.vop_link =		VOP_PANIC,
	.vop_lookup =		VOP_EBADF,
	.vop_mkdir =		VOP_PANIC,
	.vop_mknod =		VOP_PANIC,
	.vop_open =		VOP_EBADF,
	.vop_pathconf =		VOP_EBADF,
	.vop_read =		VOP_EBADF,
	.vop_readdir =		VOP_EBADF,
	.vop_readlink =		VOP_EBADF,
	.vop_reclaim =		VOP_NULL,
	.vop_remove =		VOP_PANIC,
	.vop_rename =		VOP_EBADF,
	.vop_rmdir =		VOP_PANIC,
	.vop_setattr =		VOP_EBADF,
	.vop_symlink =		VOP_PANIC,
	.vop_write =		VOP_EBADF,
};
VFS_VOP_VECTOR_REGISTER(dead_vnodeops);

/*
 * The device vnode of the image, as devfs gives it to a file system: the
 * owner of makefs may read and write it, its buffers are flushed by
 * VOP_FSYNC.
 */
static int
h2u_dev_access(struct vop_access_args *ap __unused)
{

	return (0);
}

static struct vop_vector h2u_devops = {
	.vop_default =		&default_vnodeops,
	.vop_access =		h2u_dev_access,
	.vop_fsync =		vop_stdfsync,
};
VFS_VOP_VECTOR_REGISTER(h2u_devops);

/*
 * As sys/kern/vfs_cache.c: the lockless lookup needs both of its operations
 * or none; without them the vector gets operations that must not be called.
 */
static int
h2u_vop_bad_vexec(struct vop_fplookup_vexec_args *ap)
{

	panic("%s: called on vnode %p", __func__, ap->a_vp);
}

static int
h2u_vop_bad_symlink(struct vop_fplookup_symlink_args *ap)
{

	panic("%s: called on vnode %p", __func__, ap->a_vp);
}

void
cache_vop_vector_register(struct vop_vector *v)
{

	if (v->vop_fplookup_vexec != NULL && v->vop_fplookup_symlink != NULL)
		return;
	if (v->vop_fplookup_vexec == NULL && v->vop_fplookup_symlink == NULL) {
		v->vop_fplookup_vexec = h2u_vop_bad_vexec;
		v->vop_fplookup_symlink = h2u_vop_bad_symlink;
		return;
	}
	panic("%s: invalid vop vector %p -- either all or none fplookup vops "
	    "need to be provided", __func__, v);
}

/*
 * The name cache.  h2u keeps none: every lookup goes to the file system,
 * after the search permission that vfs_cache_lookup() checks.
 */
static int
h2u_dir_check_exec(struct vnode *vp, struct componentname *cnp)
{

	if ((cnp->cn_flags & NOEXECCHECK) != 0) {
		cnp->cn_flags &= ~NOEXECCHECK;
		return (0);
	}
	return (VOP_ACCESS(vp, VEXEC, cnp->cn_cred, curthread));
}

int
vfs_cache_lookup(struct vop_lookup_args *ap)
{
	struct vnode *dvp = ap->a_dvp;
	struct componentname *cnp = ap->a_cnp;
	int error;

	*ap->a_vpp = NULL;
	if (dvp->v_type != VDIR)
		return (ENOTDIR);
	if ((cnp->cn_flags & ISLASTCN) && (dvp->v_mount->mnt_flag & MNT_RDONLY) &&
	    (cnp->cn_nameiop == DELETE || cnp->cn_nameiop == RENAME))
		return (EROFS);
	error = h2u_dir_check_exec(dvp, cnp);
	if (error != 0)
		return (error);
	return (VOP_CACHEDLOOKUP(dvp, ap->a_vpp, cnp));
}

void
cache_enter_time(struct vnode *dvp __unused, struct vnode *vp __unused,
    struct componentname *cnp __unused, struct timespec *tsp __unused,
    struct timespec *dtsp __unused)
{
}

void
cache_vop_rename(struct vnode *fdvp __unused, struct vnode *fvp __unused,
    struct vnode *tdvp __unused, struct vnode *tvp __unused,
    struct componentname *fcnp __unused, struct componentname *tcnp __unused)
{
}

void
cache_vop_rmdir(struct vnode *dvp __unused, struct vnode *vp __unused)
{
}

/*
 * The hooks vnode_if.c calls around the operations: knotes and inotify,
 * which no one watches in makefs, and the DEBUG_VFS_LOCKS checks.
 */
#define	H2U_PRE(name)	void name(void *a __unused) { }
#define	H2U_POST(name)	void name(void *a __unused, int rc __unused) { }
H2U_POST(vop_allocate_post)
H2U_POST(vop_copy_file_range_post)
H2U_POST(vop_close_post)
H2U_PRE(vop_create_pre)
H2U_POST(vop_create_post)
H2U_POST(vop_deallocate_post)
H2U_PRE(vop_whiteout_pre)
H2U_POST(vop_whiteout_post)
H2U_PRE(vop_deleteextattr_pre)
H2U_POST(vop_deleteextattr_post)
H2U_PRE(vop_link_pre)
H2U_POST(vop_link_post)
H2U_POST(vop_lookup_post)
H2U_PRE(vop_lookup_pre)
H2U_PRE(vop_mkdir_pre)
H2U_POST(vop_mkdir_post)
H2U_PRE(vop_mknod_pre)
H2U_POST(vop_mknod_post)
H2U_POST(vop_open_post)
H2U_POST(vop_read_post)
H2U_POST(vop_read_pgcache_post)
H2U_POST(vop_reclaim_post)
H2U_PRE(vop_remove_pre)
H2U_POST(vop_remove_post)
H2U_POST(vop_rename_post)
H2U_PRE(vop_rename_pre)
H2U_PRE(vop_rmdir_pre)
H2U_POST(vop_rmdir_post)
H2U_PRE(vop_setattr_pre)
H2U_POST(vop_setattr_post)
H2U_PRE(vop_setacl_pre)
H2U_POST(vop_setacl_post)
H2U_PRE(vop_setextattr_pre)
H2U_POST(vop_setextattr_post)
H2U_PRE(vop_symlink_pre)
H2U_POST(vop_symlink_post)
H2U_PRE(vop_fdatasync_debugpre)
H2U_POST(vop_fdatasync_debugpost)
H2U_PRE(vop_fplookup_vexec_debugpre)
H2U_POST(vop_fplookup_vexec_debugpost)
H2U_PRE(vop_fplookup_symlink_debugpre)
H2U_POST(vop_fplookup_symlink_debugpost)
H2U_PRE(vop_fsync_debugpre)
H2U_POST(vop_fsync_debugpost)
H2U_PRE(vop_strategy_debugpre)
H2U_PRE(vop_lock_debugpre)
H2U_POST(vop_lock_debugpost)
H2U_PRE(vop_need_inactive_debugpre)
H2U_POST(vop_need_inactive_debugpost)
H2U_POST(vop_mkdir_debugpost)

/* the debugpre of unlock does check: unlocking an unlocked vnode */
void
vop_unlock_debugpre(void *ap)
{
	struct vop_unlock_args *a = ap;

	ASSERT_VOP_LOCKED(a->a_vp, "VOP_UNLOCK");
}

void
knote(struct knlist *list __unused, long hint __unused, int lockflags __unused)
{

	panic("knote: no one watches the vnodes of makefs");
}

/* The checks of the vnode lock, as a WITNESS kernel makes them. */
void
assert_vop_locked(struct vnode *vp, const char *str)
{

	if (VOP_ISLOCKED(vp) == 0)
		panic("%s: vnode %p is not locked but should be", str, vp);
}

void
assert_vop_elocked(struct vnode *vp, const char *str)
{

	if (VOP_ISLOCKED(vp) != LK_EXCLUSIVE)
		panic("%s: vnode %p is not exclusive locked but should be",
		    str, vp);
}

void
assert_vop_unlocked(struct vnode *vp, const char *str)
{

	if (VOP_ISLOCKED(vp) == LK_EXCLUSIVE)
		panic("%s: vnode %p is locked but should not be", str, vp);
}

void
assert_vi_unlocked(struct vnode *vp, const char *str)
{

	if (vp->v_interlock.mtx_lock != 0)
		panic("%s: vnode %p interlock is locked but should not be",
		    str, vp);
}

/* vn_printf(9), short */
void
vn_printf(struct vnode *vp, const char *fmt, ...)
{
	va_list ap;

	va_start(ap, fmt);
	vprintf(fmt, ap);
	va_end(ap);
	printf("%p: type %d state %d op %p usecount %u holdcnt %u "
	    "writecount %d irflag %#x iflag %#x vflag %#x\n", vp, vp->v_type,
	    vp->v_state, vp->v_op, vp->v_usecount, vp->v_holdcnt,
	    vp->v_writecount, vp->v_irflag, vp->v_iflag, vp->v_vflag);
	printf("    lock \"%s\" %#jx\n", vp->v_vnlock->lock_object.lo_name,
	    (uintmax_t)vp->v_vnlock->lk_lock);
	if (vp->v_op != NULL && vp->v_op->vop_print != NULL &&
	    vp->v_type != VBAD)
		VOP_PRINT(vp);
}

/*
 * _vn_lock() is the kernel's (h2u_kfuncs.c); a delayed setsize comes from
 * the VM, which makefs does not have.
 */
int
vn_lock_delayed_setsize(struct vnode *vp, int flags __unused,
    const char *file __unused, int line __unused)
{

	if ((vp->v_iflag & VI_DELAYED_SETSIZE) != 0)
		panic("vn_lock: delayed setsize on vnode %p", vp);
	return (0);
}

bool
vn_isdisk_error(struct vnode *vp, int *errp)
{
	int error;

	/* the only devices are the disks of h2u_dev_create(), with a provider */
	if (vp->v_type != VCHR)
		error = ENOTBLK;
	else if (vp->v_rdev == NULL || vp->v_rdev->si_drv1 == NULL)
		error = ENXIO;
	else
		error = 0;
	*errp = error;
	return (error == 0);
}

/* The vnodes: getnewvnode() and insmntque() as in sys/kern/vfs_subr.c. */
int
getnewvnode(const char *tag, struct mount *mp, struct vop_vector *vops,
    struct vnode **vpp)
{
	struct vnode *vp;

	KASSERT(vops->registered,
	    ("%s: not registered vector op %p\n", __func__, vops));
	vp = h2u_malloc(sizeof(*vp), M_TEMP, M_WAITOK | M_ZERO);
	/* vnode_init() */
	vp->v_vnlock = &vp->v_lock;
	mtx_init(&vp->v_interlock, "vnode interlock", NULL, MTX_DEF);
	lockinit(vp->v_vnlock, PVFS, tag, VLKTIMEOUT,
	    LK_NOSHARE | LK_IS_VNODE);
	vp->v_bufobj.bo_private = vp;
	TAILQ_INIT(&vp->v_bufobj.bo_clean.bv_hd);
	TAILQ_INIT(&vp->v_bufobj.bo_dirty.bv_hd);
	/* getnewvnode() */
	vp->v_state = VSTATE_DEAD;
	vn_set_state(vp, VSTATE_UNINITIALIZED);
	vp->v_type = VNON;
	vp->v_op = vops;
	vp->v_irflag = 0;
	vp->v_holdcnt = 1;
	vp->v_usecount = 1;
	vp->v_bufobj.bo_ops = &buf_ops_bio;
	if (mp != NULL)
		vp->v_bufobj.bo_bsize = mp->mnt_stat.f_iosize;
	vp->v_hash = (uintptr_t)vp >> 8;
	*vpp = vp;
	return (0);
}

int
insmntque(struct vnode *vp, struct mount *mp)
{

	KASSERT(vp->v_mount == NULL,
	    ("insmntque: vnode already on per mount vnode list"));
	vp->v_mount = mp;
	TAILQ_INSERT_TAIL(&mp->mnt_nvnodelist, vp, v_nmntvnodes);
	mp->mnt_nvnodelistsize++;
	return (0);
}

static void
delmntque(struct vnode *vp)
{
	struct mount *mp = vp->v_mount;

	if (mp == NULL)
		return;
	TAILQ_REMOVE(&mp->mnt_nvnodelist, vp, v_nmntvnodes);
	mp->mnt_nvnodelistsize--;
	vp->v_mount = NULL;
}

/*
 * As in the kernel, a vnode no one holds is free, not freed: it stays with
 * its mount and in the hash, to be found again or reclaimed by vflush().
 * Its memory goes when it is dead and no one holds it.
 */
void
vdrop(struct vnode *vp)
{

	VNASSERT(vp->v_holdcnt > 0, vp, ("vdrop: holdcnt 0"));
	if (--vp->v_holdcnt > 0 || !VN_IS_DOOMED(vp))
		return;
	VNASSERT(vp->v_usecount == 0, vp, ("vdrop: usecount"));
	VNASSERT(vp->v_bufobj.bo_clean.bv_cnt == 0 &&
	    vp->v_bufobj.bo_dirty.bv_cnt == 0, vp, ("vdrop: buffers left"));
	lockdestroy(&vp->v_lock);
	mtx_destroy(&vp->v_interlock);
	h2u_free(vp, M_TEMP);
}

void
vref(struct vnode *vp)
{

	VNASSERT(vp->v_usecount > 0 || vp->v_holdcnt > 0, vp,
	    ("vref: vnode without references"));
	if (vp->v_usecount++ == 0)
		vp->v_holdcnt++;
}

/* As vhold(9): keeps the vnode's memory, as hammer2_vfs_sync_pmp() needs. */
void
vhold(struct vnode *vp)
{

	vp->v_holdcnt++;
}

/* VOP_INACTIVE at the last use, with the vnode exclusively locked. */
static void
vinactive(struct vnode *vp)
{

	ASSERT_VOP_ELOCKED(vp, "vinactive");
	if (VN_IS_DOOMED(vp) || (vp->v_iflag & VI_DOINGINACT) != 0)
		return;
	vp->v_iflag &= ~VI_OWEINACT;
	if (VOP_NEED_INACTIVE(vp) == 0)
		return;
	vp->v_iflag |= VI_DOINGINACT;
	VOP_INACTIVE(vp);
	vp->v_iflag &= ~VI_DOINGINACT;
}

/*
 * vput(), vrele(), vunref(): as vput_final() of the kernel.  vrele() locks
 * the vnode for VOP_INACTIVE if it can; else inactivation is owed, done
 * by vgone() at the latest, as the kernel defers it.
 */
enum h2u_put { H2U_VPUT, H2U_VRELE, H2U_VUNREF };

static void
h2u_vput_final(struct vnode *vp, enum h2u_put func)
{
	int ltype;

	VNASSERT(vp->v_usecount > 0, vp, ("vput: usecount 0"));
	if (--vp->v_usecount > 0) {
		if (func == H2U_VPUT)
			VOP_UNLOCK(vp);
		return;
	}
	switch (func) {
	case H2U_VPUT:
		ltype = VOP_ISLOCKED(vp);
		if (ltype == LK_SHARED &&
		    VOP_LOCK(vp, LK_UPGRADE | LK_NOWAIT) != 0)
			vp->v_iflag |= VI_OWEINACT;
		else
			vinactive(vp);
		VOP_UNLOCK(vp);
		break;
	case H2U_VRELE:
		if (VOP_LOCK(vp, LK_EXCLUSIVE | LK_NOWAIT) == 0) {
			vinactive(vp);
			VOP_UNLOCK(vp);
		} else
			vp->v_iflag |= VI_OWEINACT;
		break;
	case H2U_VUNREF:
		if (VOP_ISLOCKED(vp) == LK_EXCLUSIVE)
			vinactive(vp);
		else
			vp->v_iflag |= VI_OWEINACT;
		break;
	}
	vdrop(vp);
}

void
vput(struct vnode *vp)
{

	ASSERT_VOP_LOCKED(vp, "vput");
	h2u_vput_final(vp, H2U_VPUT);
}

void
vrele(struct vnode *vp)
{

	h2u_vput_final(vp, H2U_VRELE);
}

void
vunref(struct vnode *vp)
{

	ASSERT_VOP_LOCKED(vp, "vunref");
	h2u_vput_final(vp, H2U_VUNREF);
}

/* As vget(9): a reference, then the lock; the lock fails on a dead vnode. */
int
vget(struct vnode *vp, int flags)
{
	int error;

	vp->v_holdcnt++;
	error = vn_lock(vp, flags);
	if (error != 0) {
		vdrop(vp);
		return (error);
	}
	if (vp->v_usecount++ > 0)
		vp->v_holdcnt--;
	return (0);
}

/*
 * As vgonel() of sys/kern/vfs_subr.c: close an active vnode, inactivate it,
 * write and drop its buffers, VOP_RECLAIM, and leave a dead vnode.
 */
static void
vgonel(struct vnode *vp)
{
	bool active, oweinact;

	ASSERT_VOP_ELOCKED(vp, "vgonel");
	VNASSERT(vp->v_holdcnt, vp, ("vgonel: vp %p has no reference.", vp));
	if (VN_IS_DOOMED(vp))
		return;
	vp->v_irflag |= VIRF_DOOMED;
	vn_set_state(vp, VSTATE_DESTROYING);
	active = vp->v_usecount > 0;
	oweinact = (vp->v_iflag & VI_OWEINACT) != 0;
	if (active)
		VOP_CLOSE(vp, FNONBLOCK, NOCRED, curthread);
	if ((vp->v_iflag & VI_DOINGINACT) == 0) {
		do {
			if (oweinact || active) {
				/* vinactivef(): inactive even when doomed */
				vp->v_iflag &= ~VI_OWEINACT;
				vp->v_iflag |= VI_DOINGINACT;
				VOP_INACTIVE(vp);
				vp->v_iflag &= ~VI_DOINGINACT;
				oweinact = (vp->v_iflag & VI_OWEINACT) != 0;
				active = false;
			}
		} while (oweinact);
	}
	if (h2u_vinvalbuf(vp, V_SAVE) != 0)
		panic("vgone: cannot write the buffers of vnode %p", vp);
	vp->v_bufobj.bo_flag |= BO_DEAD;
	if (VOP_RECLAIM(vp))
		panic("vgone: cannot reclaim");
	VNASSERT(vp->v_object == NULL, vp,
	    ("vop_reclaim left v_object vp=%p", vp));
	delmntque(vp);
	vp->v_vnlock = &vp->v_lock;
	vp->v_op = &dead_vnodeops;
	vp->v_type = VBAD;
	vn_set_state(vp, VSTATE_DEAD);
}

static void
vgone(struct vnode *vp)
{

	vgonel(vp);
}

/* As vrecycle(9): reclaim a vnode no one uses. */
int
vrecycle(struct vnode *vp)
{

	ASSERT_VOP_ELOCKED(vp, __func__);
	if (vp->v_usecount == 0) {
		vgonel(vp);
		return (1);
	}
	return (0);
}

/* As vflush() of sys/kern/vfs_subr.c (no WRITECLOSE in makefs). */
int
vflush(struct mount *mp, int rootrefs, int flags, struct thread *td __unused)
{
	struct vnode *vp, *nvp, *rootvp = NULL;
	int busy = 0, error;

	KASSERT((flags & WRITECLOSE) == 0, ("vflush: WRITECLOSE"));
	if (rootrefs > 0) {
		KASSERT((flags & (SKIPSYSTEM | WRITECLOSE)) == 0,
		    ("vflush: bad args"));
		if ((error = VFS_ROOT(mp, LK_EXCLUSIVE, &rootvp)) != 0)
			return (error);
		vput(rootvp);
	}
	TAILQ_FOREACH_SAFE(vp, &mp->mnt_nvnodelist, v_nmntvnodes, nvp) {
		vp->v_holdcnt++;
		error = vn_lock(vp, LK_EXCLUSIVE);
		if (error != 0)
			panic("vflush: cannot lock vnode %p", vp);
		if ((flags & SKIPSYSTEM) && (vp->v_vflag & VV_SYSTEM)) {
			VOP_UNLOCK(vp);
			vdrop(vp);
			continue;
		}
		if (vp->v_usecount == 0 || (flags & FORCECLOSE))
			vgonel(vp);
		else
			busy++;
		VOP_UNLOCK(vp);
		vdrop(vp);
	}
	if (rootrefs > 0 && (flags & FORCECLOSE) == 0) {
		KASSERT(busy > 0, ("vflush: not busy"));
		VNASSERT(rootvp->v_usecount >= (u_int)rootrefs, rootvp,
		    ("vflush: usecount %d < rootrefs %d",
		     rootvp->v_usecount, rootrefs));
		if (busy == 1 && rootvp->v_usecount == (u_int)rootrefs) {
			VOP_LOCK(rootvp, LK_EXCLUSIVE);
			vgone(rootvp);
			VOP_UNLOCK(rootvp);
			busy = 0;
		}
	}
	if (busy) {
		TAILQ_FOREACH(vp, &mp->mnt_nvnodelist, v_nmntvnodes)
			if (vp->v_usecount > 0)
				vn_printf(vp, "vflush: busy vnode ");
		return (EBUSY);
	}
	for (; rootrefs > 0; rootrefs--)
		vrele(rootvp);
	return (0);
}

/*
 * The vnodes no one uses go back to their file system, as vnlru does when
 * the kernel has too many: makefs calls this where it holds no vnode lock.
 * Returns the number of vnodes left with the mount.
 */
int
h2u_vnlru(struct mount *mp, int keep)
{
	struct vnode *vp, *nvp;

	TAILQ_FOREACH_SAFE(vp, &mp->mnt_nvnodelist, v_nmntvnodes, nvp) {
		if (mp->mnt_nvnodelistsize <= keep)
			break;
		if (vp->v_usecount > 0 || (vp->v_vflag & VV_ROOT) != 0)
			continue;
		vp->v_holdcnt++;
		if (vn_lock(vp, LK_EXCLUSIVE | LK_NOWAIT) != 0)
			panic("h2u_vnlru: vnode %p locked by makefs", vp);
		if (vp->v_usecount == 0)
			vgonel(vp);
		VOP_UNLOCK(vp);
		vdrop(vp);
	}
	return (mp->mnt_nvnodelistsize);
}

/*
 * vfs_hash(9), as sys/kern/vfs_hash.c, with one list per hash value
 * modulo the table size.
 */
#define	H2U_VFSHASH	(1 << 14)
static LIST_HEAD(, vnode) h2u_vfs_hash[H2U_VFSHASH];

static void *
h2u_vfs_hash_bucket(const struct mount *mp, u_int hash)
{

	return (&h2u_vfs_hash[(hash + (uintptr_t)mp / 64) &
	    (H2U_VFSHASH - 1)]);
}

int
vfs_hash_get(const struct mount *mp, u_int hash, int flags,
    struct thread *td __unused, struct vnode **vpp, vfs_hash_cmp_t *fn,
    void *arg)
{
	LIST_HEAD(, vnode) *bucket = h2u_vfs_hash_bucket(mp, hash);
	struct vnode *vp;
	int error;

	for (;;) {
		LIST_FOREACH(vp, bucket, v_hashlist) {
			if (vp->v_hash != hash || vp->v_mount != mp)
				continue;
			if (fn != NULL && fn(vp, arg))
				continue;
			break;
		}
		if (vp == NULL) {
			*vpp = NULL;
			return (0);
		}
		error = vget(vp, flags);
		if (error == ENOENT && (flags & LK_NOWAIT) == 0)
			continue;
		if (error != 0)
			return (error);
		*vpp = vp;
		return (0);
	}
}

int
vfs_hash_insert(struct vnode *vp, u_int hash, int flags, struct thread *td,
    struct vnode **vpp, vfs_hash_cmp_t *fn, void *arg)
{
	LIST_HEAD(, vnode) *bucket = h2u_vfs_hash_bucket(vp->v_mount, hash);
	struct vnode *vp2;
	int error;

	*vpp = NULL;
	for (;;) {
		LIST_FOREACH(vp2, bucket, v_hashlist) {
			if (vp2->v_hash != hash || vp2->v_mount != vp->v_mount)
				continue;
			if (fn != NULL && fn(vp2, arg))
				continue;
			break;
		}
		if (vp2 == NULL)
			break;
		error = vget(vp2, flags);
		if (error == ENOENT && (flags & LK_NOWAIT) == 0)
			continue;
		vgone(vp);
		vput(vp);
		if (error == 0)
			*vpp = vp2;
		return (error);
	}
	vp->v_hash = hash;
	LIST_INSERT_HEAD(bucket, vp, v_hashlist);
	(void)td;
	return (0);
}

void
vfs_hash_remove(struct vnode *vp)
{

	LIST_REMOVE(vp, v_hashlist);
}

/* The mount: busy counts and the name of the device. */
int
vfs_busy(struct mount *mp, int flags __unused)
{

	if ((mp->mnt_kern_flag & MNTK_UNMOUNT) != 0)
		return (ENOENT);
	mp->mnt_ref++;
	mp->mnt_lockref++;
	return (0);
}

void
vfs_unbusy(struct mount *mp)
{

	KASSERT(mp->mnt_lockref > 0, ("vfs_unbusy: not busy"));
	mp->mnt_lockref--;
	mp->mnt_ref--;
}

void
vfs_ref(struct mount *mp)
{

	mp->mnt_ref++;
}

void
vfs_rel(struct mount *mp)
{

	KASSERT(mp->mnt_ref > 0, ("vfs_rel: no reference"));
	mp->mnt_ref--;
}

void
vfs_mountedfrom(struct mount *mp, const char *from)
{

	bzero(mp->mnt_stat.f_mntfromname, sizeof(mp->mnt_stat.f_mntfromname));
	strlcpy(mp->mnt_stat.f_mntfromname, from,
	    sizeof(mp->mnt_stat.f_mntfromname));
}

/*
 * vfs_timestamp(9) at the default precision, TSP_USEC; or the fixed time
 * of makefs -T, for images that do not depend on when they were made.
 */
static struct timespec h2u_fixed_time;
static bool h2u_time_fixed;

void
h2u_set_timestamp(const struct timespec *ts)
{

	h2u_fixed_time = *ts;
	h2u_time_fixed = true;
}

void
vfs_timestamp(struct timespec *tsp)
{
	struct timeval tv;

	if (h2u_time_fixed) {
		*tsp = h2u_fixed_time;
		return;
	}
	gettimeofday(&tv, NULL);
	TIMEVAL_TO_TIMESPEC(&tv, tsp);
}

/* Nothing limits the size of the files makefs writes. */
int
vn_rlimit_fsize(const struct vnode *vp __unused, const struct uio *uio
    __unused, struct thread *td __unused)
{

	return (0);
}

/* The lockless lookup reads v_seqc; makefs has none, the count is kept. */
void
vn_seqc_write_begin(struct vnode *vp)
{

	vp->v_seqc_users++;
}

void
vn_seqc_write_end(struct vnode *vp)
{

	VNASSERT(vp->v_seqc_users > 0, vp, ("vn_seqc_write_end"));
	vp->v_seqc_users--;
}

/* No VM: no pages to size or to get. */
int
vnode_create_vobject(struct vnode *vp __unused, off_t size __unused,
    struct thread *td __unused)
{

	return (0);
}

void
vnode_pager_setsize(struct vnode *vp __unused, vm_ooffset_t nsize __unused)
{
}

/*
 * mmap(2) and lseek(2) SEEK_DATA/SEEK_HOLE: makefs makes neither, and
 * there are no pages to get.
 */
int
vnode_pager_generic_getpages(struct vnode *vp, vm_page_t *m __unused,
    int count __unused, int *rbehind __unused, int *rahead __unused,
    vop_getpages_iodone_t iodone __unused, void *arg __unused)
{

	panic("%s: no pages in makefs (vnode %p)", __func__, vp);
}

int
vfs_bio_getpages(struct vnode *vp, struct vm_page **ma __unused,
    int count __unused, int *rbehind __unused, int *rahead __unused,
    vbg_get_lblkno_t get_lblkno __unused,
    vbg_get_blksize_t get_blksize __unused)
{

	panic("%s: no pages in makefs (vnode %p)", __func__, vp);
}

int
vn_bmap_seekhole(struct vnode *vp, u_long cmd, off_t *off __unused,
    struct ucred *cred __unused)
{

	panic("%s: makefs seeks no holes (vnode %p, cmd %#lx)", __func__, vp,
	    cmd);
}

/*
 * The image as a disk device: a cdev over a GEOM provider,
 * and its vnode, which namei(9) returns for the path of the image.
 */
struct h2u_devnode {
	const char	*hn_path;
	struct vnode	*hn_vp;
};
static struct h2u_devnode h2u_devnodes[8];

struct vnode *
h2u_dev_create(const char *path, int fd, off_t mediasize, u_int sectorsize)
{
	struct cdev *dev;
	struct vnode *vp;
	size_t i;

	for (i = 0; i < nitems(h2u_devnodes); i++)
		if (h2u_devnodes[i].hn_path == NULL)
			break;
	if (i == nitems(h2u_devnodes))
		errx(1, "hammer2: too many devices");
	dev = h2u_malloc(sizeof(*dev), M_TEMP, M_WAITOK | M_ZERO);
	dev->si_iosize_max = maxphys;
	dev->si_drv1 = h2u_g_provider(path, fd, mediasize, sectorsize);
	strlcpy(dev->si_name, path, sizeof(dev->si_name));
	getnewvnode("devfs", NULL, &h2u_devops, &vp);
	vp->v_type = VCHR;
	vp->v_rdev = dev;
	vp->v_bufobj.bo_bsize = DEV_BSIZE;
	VOP_LOCK(vp, LK_EXCLUSIVE);
	vn_set_state(vp, VSTATE_CONSTRUCTED);
	VOP_UNLOCK(vp);
	h2u_devnodes[i].hn_path = h2u_strdup(path, M_TEMP);
	h2u_devnodes[i].hn_vp = vp;
	return (vp);
}

/* namei(9) knows the devices of h2u, by their path. */
void
h2u_ndinit(struct nameidata *ndp, u_long op, uint64_t flags,
    enum uio_seg segflg, const char *namep)
{

	memset(ndp, 0, sizeof(*ndp));
	ndp->ni_cnd.cn_nameiop = op;
	ndp->ni_cnd.cn_flags = flags;
	ndp->ni_segflg = segflg;
	ndp->ni_dirp = namep;
}

void
h2u_ndfree_pnbuf(struct nameidata *ndp)
{

	KASSERT(ndp->ni_cnd.cn_pnbuf != NULL, ("NDFREE_PNBUF: no buffer"));
	ndp->ni_cnd.cn_pnbuf = NULL;
}

int
namei(struct nameidata *ndp)
{
	struct vnode *vp;
	size_t i;

	KASSERT(ndp->ni_cnd.cn_nameiop == LOOKUP,
	    ("namei: only lookups of devices"));
	for (i = 0; i < nitems(h2u_devnodes); i++)
		if (h2u_devnodes[i].hn_path != NULL &&
		    strcmp(h2u_devnodes[i].hn_path, ndp->ni_dirp) == 0)
			break;
	if (i == nitems(h2u_devnodes))
		return (ENOENT);
	vp = h2u_devnodes[i].hn_vp;
	vref(vp);
	if ((ndp->ni_cnd.cn_flags & LOCKLEAF) != 0)
		vn_lock(vp, (ndp->ni_cnd.cn_flags & LOCKSHARED) != 0 ?
		    LK_SHARED : LK_EXCLUSIVE | LK_RETRY);
	ndp->ni_vp = vp;
	ndp->ni_cnd.cn_pnbuf = __DECONST(char *, ndp->ni_dirp);
	return (0);
}

/*
 * Mounting, as vfs_domount_first() and dounmount() of
 * sys/kern/vfs_mount.c: a struct mount as vfs_mount_alloc() makes it, the
 * options "from" and "fspath", VFS_MOUNT then VFS_STATFS; at the end
 * VFS_SYNC and VFS_UNMOUNT.
 */
static struct vfsconf h2u_vfsconf_hammer2;

static void
h2u_addopt(struct vfsoptlist *opts, const char *name, const char *value)
{
	struct vfsopt *opt;

	opt = h2u_malloc(sizeof(*opt), M_TEMP, M_WAITOK | M_ZERO);
	opt->name = h2u_strdup(name, M_TEMP);
	opt->value = h2u_strdup(value, M_TEMP);
	opt->len = strlen(value) + 1;
	TAILQ_INSERT_TAIL(opts, opt, link);
}

static void
h2u_freeopts(struct vfsoptlist *opts)
{
	struct vfsopt *opt;

	while ((opt = TAILQ_FIRST(opts)) != NULL) {
		TAILQ_REMOVE(opts, opt, link);
		h2u_free(opt->name, M_TEMP);
		h2u_free(opt->value, M_TEMP);
		h2u_free(opt, M_TEMP);
	}
	h2u_free(opts, M_TEMP);
}

int
h2u_mount(struct vfsops *vfsops, const char *fstype, const char *from,
    const char *fspath, uint64_t flags, struct mount **mpp)
{
	struct vfsconf *vfc = &h2u_vfsconf_hammer2;
	struct mount *mp;
	int error;

	strlcpy(vfc->vfc_name, fstype, sizeof(vfc->vfc_name));
	vfc->vfc_vfsops = vfsops;
	mp = h2u_malloc(sizeof(*mp), M_TEMP, M_WAITOK | M_ZERO);
	/* mount_init() */
	mtx_init(&mp->mnt_mtx, "struct mount mtx", NULL, MTX_DEF);
	mtx_init(&mp->mnt_listmtx, "struct mount vlist mtx", NULL, MTX_DEF);
	lockinit(&mp->mnt_explock, PVFS, "explock", 0, 0);
	lockinit(&mp->mnt_renamelock, PVFS, "rename", 0, 0);
	mp->mnt_vfs_ops = 0;
	/* vfs_mount_alloc() */
	TAILQ_INIT(&mp->mnt_nvnodelist);
	TAILQ_INIT(&mp->mnt_lazyvnodelist);
	TAILQ_INIT(&mp->mnt_uppers);
	TAILQ_INIT(&mp->mnt_notify);
	(void)vfs_busy(mp, MBF_NOWAIT);
	mp->mnt_op = vfsops;
	mp->mnt_vfc = vfc;
	mp->mnt_stat.f_type = vfc->vfc_typenum;
	mp->mnt_gen++;
	strlcpy(mp->mnt_stat.f_fstypename, fstype, MFSNAMELEN);
	mp->mnt_cred = curthread->td_ucred;
	mp->mnt_stat.f_owner = mp->mnt_cred->cr_uid;
	strlcpy(mp->mnt_stat.f_mntonname, fspath, MNAMELEN);
	mp->mnt_iosize_max = DFLTPHYS;
	arc4random_buf(&mp->mnt_hashseed, sizeof(mp->mnt_hashseed));
	/* the options nmount(2) passes, as vfs_buildopts() makes them */
	mp->mnt_optnew = h2u_malloc(sizeof(*mp->mnt_optnew), M_TEMP,
	    M_WAITOK);
	TAILQ_INIT(mp->mnt_optnew);
	h2u_addopt(mp->mnt_optnew, "fstype", fstype);
	h2u_addopt(mp->mnt_optnew, "fspath", fspath);
	h2u_addopt(mp->mnt_optnew, "from", from);
	mp->mnt_flag = flags;
	/* vfs_domount_first() */
	error = VFS_MOUNT(mp);
	if (error != 0) {
		h2u_freeopts(mp->mnt_optnew);
		vfs_unbusy(mp);
		h2u_free(mp, M_TEMP);
		return (error);
	}
	mp->mnt_opt = mp->mnt_optnew;
	mp->mnt_optnew = NULL;
	(void)VFS_STATFS(mp, &mp->mnt_stat);
	vfs_unbusy(mp);
	*mpp = mp;
	return (0);
}

int
h2u_unmount(struct mount *mp, int flags)
{
	int error;

	mp->mnt_kern_flag |= MNTK_UNMOUNT;
	if ((flags & MNT_FORCE) == 0) {
		error = VFS_SYNC(mp, MNT_WAIT);
		if (error != 0) {
			mp->mnt_kern_flag &= ~MNTK_UNMOUNT;
			return (error);
		}
	}
	error = VFS_UNMOUNT(mp, flags);
	if (error != 0) {
		mp->mnt_kern_flag &= ~MNTK_UNMOUNT;
		return (error);
	}
	KASSERT(TAILQ_EMPTY(&mp->mnt_nvnodelist),
	    ("h2u_unmount: %d vnodes left", mp->mnt_nvnodelistsize));
	h2u_freeopts(mp->mnt_opt);
	lockdestroy(&mp->mnt_renamelock);
	lockdestroy(&mp->mnt_explock);
	mtx_destroy(&mp->mnt_listmtx);
	mtx_destroy(&mp->mnt_mtx);
	h2u_free(mp, M_TEMP);
	return (0);
}

/*
 * The SYSINITs h2u stands in for: register every vop_vector, the
 * defaults first, as the kernel resolves the inherited operations of a
 * vector through the vectors it inherits from.
 */
SET_DECLARE(h2u_vop_vectors, struct vop_vector);

void
h2u_vfs_init(void)
{
	struct vop_vector **vpp;

	vfs_vector_op_register(&default_vnodeops);
	SET_FOREACH(vpp, h2u_vop_vectors)
		if (*vpp == &fifo_specops)
			vfs_vector_op_register(*vpp);
	SET_FOREACH(vpp, h2u_vop_vectors)
		if (*vpp != &default_vnodeops && *vpp != &fifo_specops)
			vfs_vector_op_register(*vpp);
}
