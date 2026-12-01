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
 * h2u_fs.c: makefs' side of the kernel: the file system populated through
 * the vnode operations of hammer2, as the system calls do it, in the
 * order and with the locks of sys/kern/vfs_syscalls.c and vfs_vnops.c:
 * a VOP_LOOKUP for CREATE that must find nothing, then VOP_MKDIR,
 * VOP_CREATE (VOP_OPEN, VOP_WRITE, VOP_CLOSE), VOP_SYMLINK, VOP_MKNOD or
 * VOP_LINK; the attributes as chown, chmod, utimes and chflags set them.
 *
 * makefs holds no vnode lock between two calls.  That is where the dirty
 * buffers are flushed (VFS_SYNC) and the vnodes no one uses are recycled,
 * as the syncer and vnlru do in the kernel.
 */

#include <sys/param.h>
#include <sys/systm.h>
#include <sys/fcntl.h>
#include <sys/mount.h>
#include <sys/namei.h>
#include <sys/proc.h>
#include <sys/stat.h>
#include <sys/uio.h>
#include <sys/vnode.h>

#include <err.h>
#include <unistd.h>

#include "hammer2_disk.h"
#include "hammer2_ioctl.h"
#include "h2u.h"
#include "h2fs.h"

/* a node is a vnode */
#define	N2V(n)	((struct vnode *)(void *)(n))
#define	V2N(v)	((h2fs_node *)(void *)(v))

extern struct vfsops *h2u_vfsops_hammer2;
static struct vfsconf h2fs_vfc = { .vfc_name = "hammer2" };
static struct mount *h2fs_mp;
static struct vnode *h2fs_devvp;

/* flush when this many bytes are dirty, keep at most this many vnodes */
static long h2fs_maxdirty = 64L * 1024 * 1024;
static int h2fs_maxvnodes = 10000;
#define	H2FS_IOSIZE	(1024 * 1024)
static char *h2fs_iobuf;

int
h2fs_mount(const char *image, int fd, off_t size, const char *label,
    const struct timespec *now)
{
	char from[MAXPATHLEN];
	int error;

	if (now != NULL)
		h2u_set_timestamp(now);
	h2u_vfs_init();
	if ((error = h2u_vfsops_hammer2->vfs_init(&h2fs_vfc)) != 0)
		return (error);
	h2fs_devvp = h2u_dev_create(image, fd, size, DEV_BSIZE);
	if (snprintf(from, sizeof(from), "%s@%s", image, label) >=
	    (int)sizeof(from))
		return (ENAMETOOLONG);
	h2fs_iobuf = h2u_malloc(H2FS_IOSIZE, M_TEMP, M_WAITOK);
	return (h2u_mount(h2u_vfsops_hammer2, "hammer2", from, "/", 0,
	    &h2fs_mp));
}

int
h2fs_root(h2fs_node **np)
{
	struct vnode *vp;
	int error;

	error = VFS_ROOT(h2fs_mp, LK_EXCLUSIVE, &vp);
	if (error != 0)
		return (error);
	VOP_UNLOCK(vp);
	*np = V2N(vp);
	return (0);
}

/*
 * The compression and check of a directory, which the files and
 * directories created in it inherit: hammer2 setcomp and setcheck.
 */
int
h2fs_setalgo(h2fs_node *n, int comp, int check)
{
	hammer2_ioc_inode_t ino;

	memset(&ino, 0, sizeof(ino));
	if (comp >= 0) {
		ino.flags |= HAMMER2IOC_INODE_FLAG_COMP;
		ino.ip_data.meta.comp_algo = comp;
	}
	if (check >= 0) {
		ino.flags |= HAMMER2IOC_INODE_FLAG_CHECK;
		ino.ip_data.meta.check_algo = check;
	}
	/* vn_ioctl() does not lock the vnode */
	return (VOP_IOCTL(N2V(n), HAMMER2IOC_INODE_SET, &ino, FREAD | FWRITE,
	    curthread->td_ucred, curthread));
}

/* The last component of a namei(9) for CREATE, as the lookup leaves it. */
static int
h2fs_cn(struct componentname *cnp, const char *name, enum nameiop op)
{
	size_t len = strlen(name);

	if (len == 0 || strchr(name, '/') != NULL ||
	    strcmp(name, ".") == 0 || strcmp(name, "..") == 0)
		return (EINVAL);
	if (len > NAME_MAX)
		return (ENAMETOOLONG);
	memset(cnp, 0, sizeof(*cnp));
	cnp->cn_nameiop = op;
	cnp->cn_flags = ISLASTCN | LOCKPARENT | LOCKLEAF;
	cnp->cn_cred = curthread->td_ucred;
	cnp->cn_lkflags = LK_EXCLUSIVE;
	cnp->cn_pnbuf = cnp->cn_nameptr = __DECONST(char *, name);
	cnp->cn_namelen = len;
	return (0);
}

/* The lookup of the new name, with the directory locked: EEXIST if found. */
static int
h2fs_absent(struct vnode *dvp, struct componentname *cnp)
{
	struct vnode *vp;
	int error;

	ASSERT_VOP_ELOCKED(dvp, "h2fs_absent");
	error = VOP_LOOKUP(dvp, &vp, cnp);
	if (error == EJUSTRETURN)
		return (0);
	if (error == 0) {
		if (vp == dvp)
			vrele(vp);
		else
			vput(vp);
		return (EEXIST);
	}
	return (error);
}

/* The attributes of a new node, as the system calls pass them. */
static void
h2fs_vattr(struct vattr *va, __enum_uint8(vtype) type, mode_t mode)
{

	VATTR_NULL(va);
	va->va_type = type;
	va->va_mode = mode;
}

/*
 * Lock dvp, look name up, call op, unlock dvp: the new vnode comes back
 * locked and referenced, and is returned unlocked.
 */
enum h2fs_op { H2FS_MKDIR, H2FS_CREATE, H2FS_SYMLINK, H2FS_MKNOD };

static int
h2fs_new(h2fs_node *dir, const char *name, enum h2fs_op op,
    struct vattr *va, const char *target, struct vnode **vpp)
{
	struct componentname cn;
	struct vnode *dvp = N2V(dir);
	int error;

	if ((error = h2fs_cn(&cn, name, CREATE)) != 0)
		return (error);
	vn_lock(dvp, LK_EXCLUSIVE | LK_RETRY);
	error = h2fs_absent(dvp, &cn);
	if (error == 0) {
		switch (op) {
		case H2FS_MKDIR:
			error = VOP_MKDIR(dvp, vpp, &cn, va);
			break;
		case H2FS_CREATE:
			error = VOP_CREATE(dvp, vpp, &cn, va);
			break;
		case H2FS_SYMLINK:
			error = VOP_SYMLINK(dvp, vpp, &cn, va, target);
			break;
		case H2FS_MKNOD:
			error = VOP_MKNOD(dvp, vpp, &cn, va);
			break;
		}
	}
	VOP_UNLOCK(dvp);
	return (error);
}

int
h2fs_mkdir(h2fs_node *dir, const char *name, const struct stat *st,
    h2fs_node **np)
{
	struct vattr va;
	struct vnode *vp;
	int error;

	/* kern_mkdirat(): the access bits; chmod sets the others */
	h2fs_vattr(&va, VDIR, st->st_mode & ACCESSPERMS);
	error = h2fs_new(dir, name, H2FS_MKDIR, &va, NULL, &vp);
	if (error != 0)
		return (error);
	VOP_UNLOCK(vp);
	*np = V2N(vp);
	return (0);
}

/* As fsync(2): the file's buffers to the device, and the volume to disk. */
static int
h2fs_fsync(struct vnode *vp)
{
	long lru, dirty;

	h2u_buf_stats(&lru, &dirty);
	if (dirty < h2fs_maxdirty)
		return (0);
	return (VOP_FSYNC(vp, MNT_WAIT, curthread));
}

/*
 * The contents, as write(2) on a file opened for writing: the extents of
 * data of the source, in pieces of H2FS_IOSIZE; its holes stay holes.
 */
static int
h2fs_write(struct vnode *vp, const char *path, off_t size)
{
	struct thread *td = curthread;
	struct ucred *cred = td->td_ucred;
	struct vattr va;
	struct iovec iov;
	struct uio uio;
	off_t off, data, hole, end;
	ssize_t n;
	int fd, error, error2;

	if ((fd = open(path, O_RDONLY)) < 0)
		return (errno);
	error = VOP_OPEN(vp, FWRITE, cred, td, NULL);
	if (error != 0) {
		close(fd);
		return (error);
	}
	end = 0;
	for (off = 0; off < size && error == 0; off = hole) {
		data = lseek(fd, off, SEEK_DATA);
		if (data < 0) {
			if (errno != ENXIO)
				error = errno;
			break;
		}
		hole = lseek(fd, data, SEEK_HOLE);
		if (hole < 0) {
			error = errno;
			break;
		}
		hole = MIN(hole, size);
		while (data < hole) {
			n = pread(fd, h2fs_iobuf, MIN(H2FS_IOSIZE, hole - data),
			    data);
			if (n <= 0) {
				error = n < 0 ? errno : EIO;
				break;
			}
			iov.iov_base = h2fs_iobuf;
			iov.iov_len = n;
			uio.uio_iov = &iov;
			uio.uio_iovcnt = 1;
			uio.uio_offset = data;
			uio.uio_resid = n;
			uio.uio_segflg = UIO_SYSSPACE;
			uio.uio_rw = UIO_WRITE;
			uio.uio_td = td;
			/* vn_write(): IO_UNIT, and sequential */
			error = VOP_WRITE(vp, &uio,
			    IO_UNIT | (IO_SEQMAX << IO_SEQSHIFT), cred);
			if (error == 0 && uio.uio_resid != 0)
				error = EIO;
			if (error != 0)
				break;
			data += n;
			end = data;
			error = h2fs_fsync(vp);
			if (error != 0)
				break;
		}
	}
	if (error == 0 && end < size) {
		/* a hole at the end: truncate(2) to the size */
		VATTR_NULL(&va);
		va.va_size = size;
		error = VOP_SETATTR(vp, &va, cred);
	}
	error2 = VOP_CLOSE(vp, FWRITE, cred, td);
	close(fd);
	return (error != 0 ? error : error2);
}

int
h2fs_create(h2fs_node *dir, const char *name, const struct stat *st,
    const char *contents, h2fs_node **np)
{
	struct vattr va;
	struct vnode *vp;
	int error;

	/* kern_openat(): the permissions but the sticky bit */
	h2fs_vattr(&va, VREG, st->st_mode & ALLPERMS & ~S_ISTXT);
	error = h2fs_new(dir, name, H2FS_CREATE, &va, NULL, &vp);
	if (error != 0)
		return (error);
	if (st->st_size > 0)
		error = h2fs_write(vp, contents, st->st_size);
	VOP_UNLOCK(vp);
	if (error != 0) {
		vrele(vp);
		return (error);
	}
	*np = V2N(vp);
	return (0);
}

int
h2fs_symlink(h2fs_node *dir, const char *name, const struct stat *st
    __unused, const char *target, h2fs_node **np)
{
	struct vattr va;
	struct vnode *vp;
	int error;

	/* kern_symlinkat() */
	h2fs_vattr(&va, VLNK, ACCESSPERMS);
	error = h2fs_new(dir, name, H2FS_SYMLINK, &va, target, &vp);
	if (error != 0)
		return (error);
	VOP_UNLOCK(vp);
	*np = V2N(vp);
	return (0);
}

int
h2fs_mknod(h2fs_node *dir, const char *name, const struct stat *st,
    h2fs_node **np)
{
	struct vattr va;
	struct vnode *vp;
	__enum_uint8(vtype) type;
	int error;

	switch (st->st_mode & S_IFMT) {
	case S_IFCHR:
		type = VCHR;
		break;
	case S_IFBLK:
		type = VBLK;
		break;
	case S_IFIFO:
		type = VFIFO;
		break;
	case S_IFSOCK:
		type = VSOCK;
		break;
	default:
		return (EINVAL);
	}
	/* kern_mknodat(), kern_mkfifoat() */
	h2fs_vattr(&va, type, st->st_mode & ALLPERMS);
	if (type == VCHR || type == VBLK)
		va.va_rdev = st->st_rdev;
	error = h2fs_new(dir, name, H2FS_MKNOD, &va, NULL, &vp);
	if (error != 0)
		return (error);
	VOP_UNLOCK(vp);
	*np = V2N(vp);
	return (0);
}

/* As kern_linkat(): the directory locked, then the vnode. */
int
h2fs_link(h2fs_node *dir, const char *name, h2fs_node *n)
{
	struct componentname cn;
	struct vnode *dvp = N2V(dir), *vp = N2V(n);
	int error;

	if ((error = h2fs_cn(&cn, name, CREATE)) != 0)
		return (error);
	vn_lock(dvp, LK_EXCLUSIVE | LK_RETRY);
	error = h2fs_absent(dvp, &cn);
	if (error == 0) {
		vn_lock(vp, LK_EXCLUSIVE | LK_RETRY);
		error = VOP_LINK(dvp, vp, &cn);
		VOP_UNLOCK(vp);
	}
	VOP_UNLOCK(dvp);
	return (error);
}

/*
 * The attributes, as chown(2), chmod(2), utimes(2) with the birth time, and
 * chflags(2) last, as a flag like schg forbids the other changes.
 */
int
h2fs_setattr(h2fs_node *n, const struct stat *st)
{
	struct vnode *vp = N2V(n);
	struct ucred *cred = curthread->td_ucred;
	struct vattr va;
	int error;

	vn_lock(vp, LK_EXCLUSIVE | LK_RETRY);
	VATTR_NULL(&va);
	va.va_uid = st->st_uid;
	va.va_gid = st->st_gid;
	error = VOP_SETATTR(vp, &va, cred);
	if (error == 0) {
		VATTR_NULL(&va);
		va.va_mode = st->st_mode & ALLPERMS;
		error = VOP_SETATTR(vp, &va, cred);
	}
	if (error == 0) {
		VATTR_NULL(&va);
		va.va_atime = st->st_atim;
		va.va_mtime = st->st_mtim;
		if (st->st_birthtim.tv_sec != (time_t)VNOVAL)
			va.va_birthtime = st->st_birthtim;
		error = VOP_SETATTR(vp, &va, cred);
	}
	if (error == 0 && st->st_flags != 0) {
		VATTR_NULL(&va);
		va.va_flags = st->st_flags;
		error = VOP_SETATTR(vp, &va, cred);
	}
	VOP_UNLOCK(vp);
	return (error);
}

void
h2fs_release(h2fs_node *n)
{

	vrele(N2V(n));
}

/*
 * Where makefs holds no lock: write the dirty buffers when there are too
 * many (or always, with force), and give back the vnodes no one uses.
 */
int
h2fs_sync(int force)
{
	long lru, dirty;
	int error = 0;

	h2u_buf_stats(&lru, &dirty);
	if (force || dirty >= h2fs_maxdirty ||
	    h2fs_mp->mnt_nvnodelistsize > h2fs_maxvnodes) {
		error = VFS_SYNC(h2fs_mp, MNT_WAIT);
		if (error == 0)
			(void)h2u_vnlru(h2fs_mp, h2fs_maxvnodes / 2);
	}
	return (error);
}

int
h2fs_unmount(void)
{
	long lru, dirty;
	int error;

	error = h2u_unmount(h2fs_mp, 0);
	if (error != 0)
		return (error);
	h2u_buf_stats(&lru, &dirty);
	if (dirty != 0)
		panic("h2fs_unmount: %ld dirty bytes left", dirty);
	if (h2fs_devvp->v_bufobj.bo_clean.bv_cnt != 0)
		panic("h2fs_unmount: buffers of the device left");
	h2u_free(h2fs_iobuf, M_TEMP);
	return (h2u_vfsops_hammer2->vfs_uninit(&h2fs_vfc));
}
