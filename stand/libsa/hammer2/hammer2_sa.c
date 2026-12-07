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
 * libsa glue of the HAMMER2 reader, included by hammer2.c: the hammer2
 * device class (D6), the file system on top of it (D7), and the PFS and
 * root choices of the loader (D8, D9).
 *
 * Like zfs, a HAMMER2 volume is both a device and a file system.  The
 * platform probes its disk devices through archsw.arch_hammer2_probe, which
 * calls hammer2_probe_dev() for each; every volume found stays open on its
 * disk device.  hammer2:<disk>@<pfs>: then names a PFS of the volume on
 * <disk>, and the file system serves only such devices.
 */

#ifdef LOADER_GELI_SUPPORT
#include "geliboot.h"
#endif

struct h2_sadev {
	STAILQ_ENTRY(h2_sadev) d_link;
	char		d_name[DEV_DEVLEN];	/* "disk0p2" */
	int		d_fd;
	u_int		d_secsz;
	size_t		d_bouncesz;
	char		*d_bounce;
	struct h2_vol	d_vol;
};

static STAILQ_HEAD(, h2_sadev) h2_sadevs = STAILQ_HEAD_INITIALIZER(h2_sadevs);

struct h2_safile {
	struct h2_pfs	f_pfs;
	struct h2_inode	f_ino;
	uint64_t	f_cookie;	/* readdir position */
};

static struct h2_sadev *
h2_sadev_find(const char *name)
{
	struct h2_sadev *d;

	STAILQ_FOREACH(d, &h2_sadevs, d_link) {
		if (strcmp(d->d_name, name) == 0)
			return (d);
	}
	return (NULL);
}

/* Sector-aligned reads of the disk device, through a bounce buffer. */
static int
h2_sa_read(void *arg, uint64_t off, void *buf, size_t len)
{
	struct h2_sadev *d = arg;
	uint64_t start;
	size_t head, total, n;
	char *dst = buf;

	while (len > 0) {
		start = off - off % d->d_secsz;
		head = off - start;
		n = MIN(len, d->d_bouncesz - head);
		total = roundup(head + n, d->d_secsz);
		if (total > d->d_bouncesz) {
			total -= d->d_secsz;
			n = total - head;
		}
		if (lseek(d->d_fd, start, SEEK_SET) != (off_t)start)
			return (EIO);
		if (read(d->d_fd, d->d_bounce, total) != (ssize_t)total)
			return (EIO);
		memcpy(dst, d->d_bounce + head, n);
		dst += n;
		off += n;
		len -= n;
	}
	return (0);
}

int
hammer2_probe_dev(const char *devname)
{
	struct h2_sadev *d;
	uint64_t mediasize;
	size_t len;
	int error;

	len = strlen(devname);
	if (len == 0 || len >= DEV_DEVLEN)
		return (EINVAL);
	d = calloc(1, sizeof(*d));
	if (d == NULL)
		return (ENOMEM);
	strlcpy(d->d_name, devname, sizeof(d->d_name));
	if (d->d_name[len - 1] == ':')
		d->d_name[len - 1] = '\0';
	if (h2_sadev_find(d->d_name) != NULL) {
		free(d);
		return (0);
	}
#ifdef LOADER_GELI_SUPPORT
	/* a HAMMER2 root on the boot disk is encrypted without -g */
	geli_accept_noflag(geli_on_boot_disk(devname));
#endif
	d->d_fd = open(devname, O_RDONLY);
#ifdef LOADER_GELI_SUPPORT
	geli_accept_noflag(false);
#endif
	if (d->d_fd < 0) {
		free(d);
		return (ENXIO);
	}
	if (ioctl(d->d_fd, DIOCGSECTORSIZE, &d->d_secsz) != 0 ||
	    d->d_secsz == 0 || d->d_secsz > HAMMER2_PBUFSIZE)
		d->d_secsz = DEV_BSIZE;
	if (ioctl(d->d_fd, DIOCGMEDIASIZE, &mediasize) != 0)
		mediasize = 0;
	d->d_bouncesz = HAMMER2_PBUFSIZE + 2 * d->d_secsz;
	d->d_bounce = malloc(d->d_bouncesz);
	if (d->d_bounce == NULL) {
		error = ENOMEM;
		goto fail;
	}
	error = h2_vol_init(&d->d_vol, h2_sa_read, d, mediasize, true,
	    d->d_name);
	if (error != 0)
		goto fail;
	STAILQ_INSERT_TAIL(&h2_sadevs, d, d_link);
	return (0);
fail:
	h2_vol_fini(&d->d_vol);
	free(d->d_bounce);
	close(d->d_fd);
	free(d);
	return (error);
}

static int
h2_print_pfs(void *arg, const char *name)
{
	char line[DEV_DEVLEN + HAMMER2_PFSNAMELEN + 32];

	snprintf(line, sizeof(line), "      hammer2:%s@%s:\n", (char *)arg,
	    name);
	return (pager_output(line));
}

static int
h2_list_pfs(void *arg, const char *name)
{
	printf(" %s", name);
	return (0);
}

struct h2_bectx {
	const char	*disk;
	int		n;
};

static int
h2_be_publish(void *arg, const char *name)
{
	struct h2_bectx *ctx = arg;
	char var[32], val[sizeof("hammer2:") + DEV_DEVLEN + HAMMER2_PFSNAMELEN];

	/* boot environments are ROOT and ROOT.<name> (hammer2be(8)) */
	if (strcmp(name, "ROOT") != 0 && strncmp(name, "ROOT.", 5) != 0)
		return (0);
	snprintf(var, sizeof(var), "bootenvs[%d]", ctx->n++);
	snprintf(val, sizeof(val), "hammer2:%s@%s", ctx->disk, name);
	setenv(var, val, 1);
	return (0);
}

/*
 * The boot environments of the volume on disk, for the loader menu (D12):
 * hammer2_be_root, hammer2_be_active and bootenvs[N] / bootenvs_count, as
 * devspecs, like zfs publishes zfs_be_root, zfs_be_active and bootenvs.
 */
static void
h2_bootenvs(struct h2_sadev *d, const char *pfs)
{
	struct h2_bectx ctx;
	char val[sizeof("hammer2:") + DEV_DEVLEN + HAMMER2_PFSNAMELEN];

	snprintf(val, sizeof(val), "hammer2:%s", d->d_name);
	setenv("hammer2_be_root", val, 1);
	snprintf(val, sizeof(val), "hammer2:%s@%s", d->d_name, pfs);
	setenv("hammer2_be_active", val, 1);
	ctx.disk = d->d_name;
	ctx.n = 0;
	(void)h2_pfs_foreach(&d->d_vol, h2_be_publish, &ctx);
	snprintf(val, sizeof(val), "%d", ctx.n);
	setenv("bootenvs_count", val, 1);
}

int
hammer2_boot_pfs(const char *disk, char *pfs, size_t size)
{
	struct h2_sadev *d;
	struct h2_inode *ino;
	const char *be;
	int error;

	d = h2_sadev_find(disk);
	if (d == NULL)
		return (ENXIO);
	ino = malloc(sizeof(*ino));
	if (ino == NULL)
		return (ENOMEM);
	be = getenv("hammer2_be");
	if (be != NULL && *be != '\0') {
		error = h2_pfs_lookup(&d->d_vol, be, ino);
		if (error == 0) {
			free(ino);
			strlcpy(pfs, be, size);
			h2_bootenvs(d, pfs);
			return (0);
		}
		printf("hammer2: %s: hammer2_be=\"%s\": no such PFS\n", disk,
		    be);
	}
	error = h2_pfs_lookup(&d->d_vol, "ROOT", ino);
	free(ino);
	if (error == 0) {
		strlcpy(pfs, "ROOT", size);
		h2_bootenvs(d, pfs);
		return (0);
	}
	printf("hammer2: %s: no PFS to boot (neither hammer2_be nor ROOT); "
	    "PFSes:", disk);
	(void)h2_pfs_foreach(&d->d_vol, h2_list_pfs, NULL);
	printf("\n");
	return (ENOENT);
}

int
hammer2_currdev_rootspec(const char *currdev, char *buf, size_t size)
{
	struct devdesc *dev;
	struct hammer2_devdesc *hdev;
	struct h2_sadev *d;
	char fsid[40];
	int error;

	error = devparse(&dev, currdev, NULL);
	if (error != 0)
		return (error);
	if (dev->d_dev != &hammer2_dev) {
		free(dev);
		return (EINVAL);
	}
	hdev = (struct hammer2_devdesc *)dev;
	d = h2_sadev_find(hdev->d_disk);
	if (d == NULL) {
		free(dev);
		return (ENXIO);
	}
	hammer2_format_fsid(&d->d_vol.v_fsid, fsid, sizeof(fsid));
	snprintf(buf, size, "hammer2:/dev/hammer2id/%s@%s", fsid,
	    hdev->d_pfs);
	free(dev);
	return (0);
}

/*
 * Device class
 */

static int
hammer2_dev_init(void)
{
	if (archsw.arch_hammer2_probe != NULL)
		archsw.arch_hammer2_probe();
	return (0);
}

static int
hammer2_dev_strategy(void *devdata, int rw, daddr_t dblk, size_t size,
    char *buf, size_t *rsize)
{
	return (ENOSYS);
}

static int
hammer2_dev_open(struct open_file *f, ...)
{
	struct hammer2_devdesc *dev;
	struct h2_sadev *d;
	struct h2_inode *ino;
	va_list ap;
	int error;

	va_start(ap, f);
	dev = va_arg(ap, struct hammer2_devdesc *);
	va_end(ap);
	d = h2_sadev_find(dev->d_disk);
	if (d == NULL) {
		/*
		 * Not found by the platform probe: a GELI partition of another
		 * disk is left locked then (geli_probe_begin()).  Named here
		 * (rootdev, set currdev), it is probed now, and asked for.
		 */
		char name[DEV_DEVLEN + 1];

		snprintf(name, sizeof(name), "%s:", dev->d_disk);
		if (hammer2_probe_dev(name) != 0 ||
		    (d = h2_sadev_find(dev->d_disk)) == NULL)
			return (ENXIO);
	}
	ino = malloc(sizeof(*ino));
	if (ino == NULL)
		return (ENOMEM);
	error = h2_pfs_lookup(&d->d_vol, dev->d_pfs, ino);
	free(ino);
	if (error != 0)
		return (error == ENOENT ? ENXIO : error);
	dev->dd.d_opendata = d;
	return (0);
}

static int
hammer2_dev_close(struct open_file *f)
{
	return (0);
}

static int
hammer2_dev_print(int verbose)
{
	struct h2_sadev *d;
	char line[DEV_DEVLEN + 96], fsid[40];
	int ret;

	if (STAILQ_EMPTY(&h2_sadevs))
		return (0);
	printf("%s devices:", hammer2_dev.dv_name);
	if ((ret = pager_output("\n")) != 0)
		return (ret);
	STAILQ_FOREACH(d, &h2_sadevs, d_link) {
		hammer2_format_fsid(&d->d_vol.v_fsid, fsid, sizeof(fsid));
		snprintf(line, sizeof(line),
		    "    %s: HAMMER2 version %u, fsid %s, header %d\n",
		    d->d_name, d->d_vol.v_version, fsid, d->d_vol.v_zone);
		if ((ret = pager_output(line)) != 0)
			return (ret);
		ret = h2_pfs_foreach(&d->d_vol, h2_print_pfs, d->d_name);
		if (ret != 0)
			return (ret > 0 ? 0 : ret);
	}
	return (0);
}

static char *
hammer2_fmtdev(struct devdesc *vdev)
{
	static char buf[sizeof("hammer2:") + DEV_DEVLEN + HAMMER2_PFSNAMELEN +
	    2];
	struct hammer2_devdesc *dev = (struct hammer2_devdesc *)vdev;

	snprintf(buf, sizeof(buf), "%s:%s@%s:", vdev->d_dev->dv_name,
	    dev->d_disk, dev->d_pfs);
	return (buf);
}

static bool
hammer2_match(struct devsw *dv, const char *devspec)
{
	return (strncmp(devspec, "hammer2:", 8) == 0);
}

/* hammer2:<disk>@<pfs>:[path] */
static int
hammer2_parsedev(struct devdesc **idev, const char *devspec,
    const char **path)
{
	struct hammer2_devdesc *dev;
	const char *disk, *at, *end;

	if (strncmp(devspec, "hammer2:", 8) != 0)
		return (EINVAL);
	disk = devspec + 8;
	at = strchr(disk, '@');
	if (at == NULL || at == disk || at - disk >= DEV_DEVLEN)
		return (EINVAL);
	end = strchr(at + 1, ':');
	if (end == NULL || end == at + 1 || end - (at + 1) > HAMMER2_PFSNAMELEN)
		return (EINVAL);
	dev = calloc(1, sizeof(*dev));
	if (dev == NULL)
		return (ENOMEM);
	memcpy(dev->d_disk, disk, at - disk);
	memcpy(dev->d_pfs, at + 1, end - (at + 1));
	dev->dd.d_dev = &hammer2_dev;
	if (path != NULL)
		*path = end + 1;
	*idev = &dev->dd;
	return (0);
}

struct devsw hammer2_dev = {
	.dv_name = "hammer2",
	.dv_type = DEVT_HAMMER2,
	.dv_init = hammer2_dev_init,
	.dv_strategy = hammer2_dev_strategy,
	.dv_open = hammer2_dev_open,
	.dv_close = hammer2_dev_close,
	.dv_ioctl = noioctl,
	.dv_print = hammer2_dev_print,
	.dv_cleanup = nullsys,
	.dv_fmtdev = hammer2_fmtdev,
	.dv_parsedev = hammer2_parsedev,
	.dv_match = hammer2_match,
};

/*
 * File system
 */

static int
hammer2_open(const char *path, struct open_file *f)
{
	struct hammer2_devdesc *dev;
	struct h2_sadev *d;
	struct h2_safile *hf;
	int error;

	if (f->f_dev != &hammer2_dev)
		return (EINVAL);
	dev = f->f_devdata;
	d = h2_sadev_find(dev->d_disk);
	if (d == NULL)
		return (ENXIO);
	hf = calloc(1, sizeof(*hf));
	if (hf == NULL)
		return (ENOMEM);
	error = h2_pfs_open(&d->d_vol, dev->d_pfs, &hf->f_pfs);
	if (error == 0)
		error = h2_resolve(&hf->f_pfs, path, &hf->f_ino);
	if (error != 0) {
		free(hf);
		return (error);
	}
	f->f_offset = 0;
	f->f_fsdata = hf;
	return (0);
}

static int
hammer2_close(struct open_file *f)
{
	free(f->f_fsdata);
	f->f_fsdata = NULL;
	return (0);
}

static int
hammer2_read(struct open_file *f, void *buf, size_t size, size_t *resid)
{
	struct h2_safile *hf = f->f_fsdata;
	size_t n;
	int error;

	if (hf->f_ino.ip.meta.type == HAMMER2_OBJTYPE_DIRECTORY)
		return (EISDIR);
	if (f->f_offset < 0)
		return (EINVAL);
	error = h2_read(hf->f_pfs.p_vol, &hf->f_ino, f->f_offset, buf, size,
	    &n);
	if (error != 0) {
		if (error == EIO)
			printf("hammer2: read error (check code or media) at "
			    "offset %jd\n", (intmax_t)f->f_offset);
		return (error);
	}
	f->f_offset += n;
	if (resid != NULL)
		*resid = size - n;
	return (0);
}

static off_t
hammer2_seek(struct open_file *f, off_t offset, int where)
{
	struct h2_safile *hf = f->f_fsdata;
	off_t base;

	switch (where) {
	case SEEK_SET:
		base = 0;
		break;
	case SEEK_CUR:
		base = f->f_offset;
		break;
	case SEEK_END:
		base = hf->f_ino.ip.meta.size;
		break;
	default:
		errno = EINVAL;
		return (-1);
	}
	if (base + offset < 0) {
		errno = EINVAL;
		return (-1);
	}
	f->f_offset = base + offset;
	return (f->f_offset);
}

static int
hammer2_stat(struct open_file *f, struct stat *sb)
{
	struct h2_safile *hf = f->f_fsdata;

	h2_stat(&hf->f_ino, sb);
	return (0);
}

static int
hammer2_readdir(struct open_file *f, struct dirent *d)
{
	struct h2_safile *hf = f->f_fsdata;
	char name[HAMMER2_INODE_MAXNAME + 1];
	hammer2_tid_t inum;
	size_t len;
	uint8_t dtype;
	int error;

	for (;;) {
		error = h2_readdir(&hf->f_pfs, &hf->f_ino, &hf->f_cookie, name,
		    &len, &dtype, &inum);
		if (error != 0)
			return (error);
		if (len < sizeof(d->d_name))
			break;
		/* does not fit in a struct dirent: skip it */
	}
	d->d_fileno = inum;
	d->d_type = dtype;
	d->d_namlen = len;
	memcpy(d->d_name, name, len + 1);
	return (0);
}

struct fs_ops hammer2_fsops = {
	.fs_name = "hammer2",
	.fo_open = hammer2_open,
	.fo_close = hammer2_close,
	.fo_read = hammer2_read,
	.fo_write = null_write,
	.fo_seek = hammer2_seek,
	.fo_stat = hammer2_stat,
	.fo_readdir = hammer2_readdir,
};
