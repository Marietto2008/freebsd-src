/*
 * h2u_prova3.c -- P6 (b) tappa 3: volume vuoto creato da mkfs_hammer2 su un file, poi montato con hammer2 del kernel
 * attraverso h2u: statfs, radice, getattr, sync, unmount. Uso: h2u_prova3 immagine dimensione_in_MB.
 * Compilato con le opzioni del kernel (KCFLAGS di makefs_collega.sh).   [claude 01/12/2026]
 */
#include <sys/param.h>
#include <sys/fcntl.h>
#include <sys/mount.h>
#include <sys/proc.h>
#include <sys/stat.h>
#include <sys/vnode.h>
#include <err.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

#include "h2u.h"

extern struct vfsops *h2u_vfsops_hammer2;
int prova_mkfs(const char *path, const char *label);

int
main(int argc, char **argv)
{
	struct vfsconf vfc = { .vfc_name = "hammer2" };
	struct statfs sb;
	struct vattr va;
	struct mount *mp;
	struct vnode *devvp, *vp;
	char from[MAXPATHLEN];
	long lru, dirty;
	off_t size;
	int fd, error;

	if (argc != 3)
		errx(1, "uso: h2u_prova3 immagine MB");
	size = strtoll(argv[2], NULL, 0) * 1024 * 1024;
	fd = open(argv[1], O_RDWR | O_CREAT | O_TRUNC, 0644);
	if (fd < 0 || ftruncate(fd, size) != 0)
		err(1, "%s", argv[1]);
	close(fd);
	prova_mkfs(argv[1], "ROOT");

	fd = open(argv[1], O_RDWR);
	if (fd < 0)
		err(1, "%s", argv[1]);
	h2u_vfs_init();
	if ((error = h2u_vfsops_hammer2->vfs_init(&vfc)) != 0)
		errc(1, error, "vfs_init");
	devvp = h2u_dev_create(argv[1], fd, size, DEV_BSIZE);
	snprintf(from, sizeof(from), "%s@ROOT", argv[1]);
	error = h2u_mount(h2u_vfsops_hammer2, "hammer2", from, "/h2u", 0, &mp);
	printf("mount: %d\n", error);
	if (error != 0)
		return (1);

	error = VFS_STATFS(mp, &sb);
	printf("statfs: %d bsize %ju iosize %ju blocks %ju bfree %ju files %ju "
	    "ffree %ju from %s\n", error, (uintmax_t)sb.f_bsize,
	    (uintmax_t)sb.f_iosize, (uintmax_t)sb.f_blocks,
	    (uintmax_t)sb.f_bfree, (uintmax_t)sb.f_files,
	    (uintmax_t)sb.f_ffree, sb.f_mntfromname);

	error = VFS_ROOT(mp, LK_EXCLUSIVE, &vp);
	printf("root: %d\n", error);
	if (error == 0) {
		error = VOP_GETATTR(vp, &va, curthread->td_ucred);
		printf("getattr: %d type %d mode %o nlink %ju fileid %ju "
		    "size %ju uid %u gid %u\n", error, va.va_type,
		    va.va_mode, (uintmax_t)va.va_nlink,
		    (uintmax_t)va.va_fileid, (uintmax_t)va.va_size,
		    va.va_uid, va.va_gid);
		vput(vp);
	}

	error = h2u_unmount(mp, 0);
	printf("unmount: %d\n", error);
	h2u_buf_stats(&lru, &dirty);
	printf("buffers after unmount: lru %ld dirty %ld\n", lru, dirty);
	printf("device vnode: usecount %u holdcnt %u clean %d dirty %d\n",
	    devvp->v_usecount, devvp->v_holdcnt,
	    devvp->v_bufobj.bo_clean.bv_cnt, devvp->v_bufobj.bo_dirty.bv_cnt);
	error = h2u_vfsops_hammer2->vfs_uninit(&vfc);
	printf("vfs_uninit: %d\n", error);
	close(fd);
	return (0);
}
