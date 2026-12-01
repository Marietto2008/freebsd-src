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
 * makefs -t hammer2: a HAMMER2 volume, made by the code of newfs_hammer2
 * and filled by the kernel's hammer2, which runs in makefs through the
 * userland layer of hammer2/ (h2u).  This file is makefs' side: options,
 * size, the walk of the tree; hammer2/h2u_fs.c does the vnode operations.
 */

#include <sys/param.h>
#include <sys/stat.h>

#include <assert.h>
#include <err.h>
#include <fcntl.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <util.h>

#include "makefs.h"
#include "mkfs_hammer2.h"
#include "hammer2/h2fs.h"

/* "LOCAL" is the first label of newfs_hammer2; makefs adds one PFS */
#define	HAMMER2_DEFAULT_LABEL	"ROOT"

typedef struct {
	char	label[HAMMER2_INODE_MAXNAME];
	char	*comp;			/* none, autozero, lz4, zlib[:level] */
	char	*check;			/* none, disabled, crc32, xxhash64, ... */
	int	comp_algo;		/* -1: as newfs_hammer2 leaves it */
	int	check_algo;
} hammer2_opt_t;

void
hammer2_prep_opts(fsinfo_t *fsopts)
{
	hammer2_opt_t *h2_opt = ecalloc(1, sizeof(*h2_opt));
	const option_t hammer2_options[] = {
		{ 'L', "label", h2_opt->label, OPT_STRARRAY, 1,
		    sizeof(h2_opt->label), "PFS label (default ROOT)" },
		{ 'c', "comp", &h2_opt->comp, OPT_STRPTR, 0, 0,
		    "compression: none, autozero, lz4, zlib[:6-9]" },
		{ 'k', "check", &h2_opt->check, OPT_STRPTR, 0, 0,
		    "check: none, disabled, crc32, xxhash64, sha192" },
		{ .name = NULL }
	};

	strlcpy(h2_opt->label, HAMMER2_DEFAULT_LABEL, sizeof(h2_opt->label));
	h2_opt->comp_algo = -1;
	h2_opt->check_algo = -1;
	fsopts->fs_specific = h2_opt;
	fsopts->fs_options = copy_opts(hammer2_options);
	fsopts->sectorsize = DEV_BSIZE;
}

void
hammer2_cleanup_opts(fsinfo_t *fsopts)
{
	hammer2_opt_t *h2_opt = fsopts->fs_specific;

	free(h2_opt->comp);
	free(h2_opt->check);
	free(h2_opt);
	free(fsopts->fs_options);
}

int
hammer2_parse_opts(const char *option, fsinfo_t *fsopts)
{
	option_t *hammer2_options = fsopts->fs_options;

	assert(option != NULL);
	if (debug & DEBUG_FS_PARSE_OPTS)
		printf("hammer2_parse_opts: got `%s'\n", option);
	return (set_option(hammer2_options, option, NULL, 0) == -1 ? 0 : 1);
}

/* The names of hammer2 setcomp and setcheck. */
static void
hammer2_algos(hammer2_opt_t *h2_opt)
{
	static const char *comps[] = HAMMER2_COMP_STRINGS;
	static const char *checks[] = HAMMER2_CHECK_STRINGS;
	char *s, *level;
	int i, lvl;

	if (h2_opt->comp != NULL) {
		s = estrdup(h2_opt->comp);
		if ((level = strchr(s, ':')) != NULL)
			*level++ = '\0';
		for (i = 0; i < HAMMER2_COMP_STRINGS_COUNT; i++)
			if (strcasecmp(s, comps[i]) == 0)
				break;
		if (i == HAMMER2_COMP_STRINGS_COUNT)
			errx(1, "unknown compression `%s'", s);
		lvl = 0;
		if (level != NULL) {
			lvl = (int)strtol(level, NULL, 10);
			if (i != HAMMER2_COMP_ZLIB || lvl < 6 || lvl > 9)
				errx(1, "unsupported level %s for %s", level,
				    s);
		}
		h2_opt->comp_algo = HAMMER2_ENC_ALGO(i) |
		    HAMMER2_ENC_LEVEL(lvl);
		free(s);
	}
	if (h2_opt->check != NULL) {
		for (i = 0; i < HAMMER2_CHECK_STRINGS_COUNT; i++)
			if (strcasecmp(h2_opt->check, checks[i]) == 0)
				break;
		if (i == HAMMER2_CHECK_STRINGS_COUNT ||
		    i == HAMMER2_CHECK_FREEMAP)
			errx(1, "unknown check `%s'", h2_opt->check);
		h2_opt->check_algo = i;
	}
}

/*
 * The size, when -s does not give it: what the tree needs as hammer2
 * stores it uncompressed (data in blocks of up to 64 KiB, an inode of
 * 1 KiB for each entry and its directory entry), with room for the copies
 * of the flushes and the freemap, plus the reserved areas of newfs.
 */
/*
 * The bytes hammer2 allocates for size bytes of a file without holes: up to
 * 512 in the inode, else full blocks of 64 KiB and a last one of a power of
 * two from 1 KiB.
 */
static off_t
hammer2_blocks(off_t size)
{
	off_t tail = size % HAMMER2_PBUFSIZE, last = HAMMER2_ALLOC_MIN;

	if (size <= HAMMER2_EMBEDDED_BYTES)
		return (0);
	while (last < tail)
		last <<= 1;
	return (rounddown(size, HAMMER2_PBUFSIZE) + (tail != 0 ? last : 0));
}

/* The same, without the holes of the file: each extent of data. */
static off_t
hammer2_datasize(fsnode *cur)
{
	char path[MAXPATHLEN + 1];
	off_t size = cur->inode->st.st_size, off, data, hole, bytes = 0;
	int fd;

	if (cur->contents == NULL)
		snprintf(path, sizeof(path), "%s/%s/%s", cur->root, cur->path,
		    cur->name);
	if ((fd = open(cur->contents != NULL ? cur->contents : path,
	    O_RDONLY)) < 0)
		return (hammer2_blocks(size));
	if (lseek(fd, 0, SEEK_HOLE) >= size) {
		close(fd);
		return (hammer2_blocks(size));
	}
	for (off = 0; off < size; off = hole) {
		if ((data = lseek(fd, off, SEEK_DATA)) < 0)
			break;
		if ((hole = lseek(fd, data, SEEK_HOLE)) < 0) {
			bytes = size;
			break;
		}
		hole = MIN(hole, size);
		bytes += roundup(hole, HAMMER2_PBUFSIZE) -
		    rounddown(data, HAMMER2_PBUFSIZE);
	}
	close(fd);
	return (MIN(bytes, roundup(size, HAMMER2_PBUFSIZE)));
}

static void
hammer2_size_dir(fsnode *root, fsinfo_t *fsopts, off_t *bytes, off_t *nodes)
{
	fsnode *cur;

	for (cur = root; cur != NULL; cur = cur->next) {
		if (FSNODE_EXCLUDE_P(fsopts, cur))
			continue;
		(*nodes)++;
		if ((cur->type & S_IFMT) == S_IFREG &&
		    (cur->inode->flags & FI_SIZED) == 0) {
			cur->inode->flags |= FI_SIZED;
			*bytes += hammer2_datasize(cur);
		}
		if (cur->child != NULL)
			hammer2_size_dir(cur->child, fsopts, bytes, nodes);
	}
}

static void
hammer2_size(fsnode *root, fsinfo_t *fsopts)
{
	off_t bytes = 0, nodes = 0, size;

	hammer2_size_dir(root, fsopts, &bytes, &nodes);
	size = bytes + nodes * 2 * HAMMER2_INODE_BYTES;
	size += size / 4;
	size += HAMMER2_BOOT_NOM_BYTES + HAMMER2_AUX_NOM_BYTES +
	    256 * 1024 * 1024;
	if (fsopts->minsize > size)
		size = fsopts->minsize;
	size = roundup(size, HAMMER2_NEWFS_ALIGN);
	if (fsopts->maxsize > 0 && size > fsopts->maxsize)
		errx(1, "the image needs %jd bytes, more than maxsize %jd",
		    (intmax_t)size, (intmax_t)fsopts->maxsize);
	fsopts->size = size;
}

/*
 * The file flags hammer2_setattr() accepts; the others (UF_ARCHIVE, which
 * ZFS sets on every file, UF_HIDDEN, ...) are left out, with a warning, as
 * cp -p does on a file system without them.
 */
#define	HAMMER2_SETTABLE_FLAGS	(SF_APPEND | SF_IMMUTABLE | SF_NOUNLINK | \
	UF_APPEND | UF_IMMUTABLE | UF_NOUNLINK | UF_NODUMP)

static int
hammer2_setattr(h2fs_node *n, const struct stat *st, const char *path,
    bool flags)
{
	static u_long warned;
	struct stat st2;
	u_long lost;
	char *s;

	st2 = *st;
	if (!flags)
		st2.st_flags = 0;
	lost = st2.st_flags & ~HAMMER2_SETTABLE_FLAGS;
	if ((lost & ~warned) != 0) {
		s = fflagstostr(lost & ~warned);
		warnx("%s: hammer2 has no file flags %s, left out here and "
		    "on the other files", path, s);
		free(s);
		warned |= lost;
	}
	st2.st_flags &= HAMMER2_SETTABLE_FLAGS;
	return (h2fs_setattr(n, &st2));
}

/*
 * The tree, level by level: directories first created, filled, then given
 * their attributes, so that their times are the last ones set.  An inode
 * with more than one name keeps its node for the next links.
 */
static void
hammer2_populate(const char *dir, h2fs_node *dnode, fsnode *root,
    fsinfo_t *fsopts)
{
	fsnode *cur;
	h2fs_node *n;
	char path[MAXPATHLEN + 1];
	const char *contents;
	struct stat *st;
	bool links;
	int error;

	for (cur = root; cur != NULL; cur = cur->next) {
		if (strcmp(cur->name, ".") == 0 ||
		    FSNODE_EXCLUDE_P(fsopts, cur))
			continue;
		if (snprintf(path, sizeof(path), "%s/%s", dir, cur->name) >=
		    (int)sizeof(path))
			errx(1, "Pathname too long.");
		st = &cur->inode->st;
		if (cur->inode->param != NULL) {
			error = h2fs_link(dnode, cur->name, cur->inode->param);
			if (error != 0)
				errc(1, error, "link %s", path);
			continue;
		}
		switch (cur->type & S_IFMT) {
		case S_IFDIR:
			error = h2fs_mkdir(dnode, cur->name, st, &n);
			if (error != 0)
				errc(1, error, "mkdir %s", path);
			if (cur->child != NULL)
				hammer2_populate(path, n, cur->child, fsopts);
			break;
		case S_IFREG:
			if (cur->contents == NULL)
				snprintf(path, sizeof(path), "%s/%s/%s",
				    cur->root, cur->path, cur->name);
			contents = cur->contents != NULL ? cur->contents : path;
			error = h2fs_create(dnode, cur->name, st, contents, &n);
			if (error != 0)
				errc(1, error, "create %s", contents);
			break;
		case S_IFLNK:
			error = h2fs_symlink(dnode, cur->name, st, cur->symlink,
			    &n);
			if (error != 0)
				errc(1, error, "symlink %s", path);
			break;
		default:
			error = h2fs_mknod(dnode, cur->name, st, &n);
			if (error != 0)
				errc(1, error, "mknod %s", path);
			break;
		}
		/*
		 * A file with more names gets its flags after the last link:
		 * no link to an immutable file.
		 */
		links = cur->inode->nlink > 1 && (cur->type & S_IFMT) != S_IFDIR;
		error = hammer2_setattr(n, st, path, !links);
		if (error != 0)
			errc(1, error, "attributes of %s", path);
		if (links)
			cur->inode->param = n;
		else
			h2fs_release(n);
		error = h2fs_sync(0);
		if (error != 0)
			errc(1, error, "sync");
	}
}

/* The nodes kept for the links: their flags, now that all names are made. */
static void
hammer2_release_links(const char *dir, fsnode *root)
{
	fsnode *cur;
	char path[MAXPATHLEN + 1];
	int error;

	for (cur = root; cur != NULL; cur = cur->next) {
		snprintf(path, sizeof(path), "%s/%s", dir, cur->name);
		if (cur->inode->param != NULL) {
			if (cur->inode->st.st_flags != 0) {
				error = hammer2_setattr(cur->inode->param,
				    &cur->inode->st, path, true);
				if (error != 0)
					errc(1, error, "flags of %s", path);
			}
			h2fs_release(cur->inode->param);
			cur->inode->param = NULL;
		}
		if (cur->child != NULL && strcmp(cur->name, ".") != 0)
			hammer2_release_links(path, cur->child);
	}
}

void
hammer2_makefs(const char *image, const char *dir, fsnode *root,
    fsinfo_t *fsopts)
{
	hammer2_opt_t *h2_opt = fsopts->fs_specific;
	hammer2_mkfs_options_t opt;
	struct timespec stamp;
	h2fs_node *rootnode;
	char devpath[MAXPATHLEN];
	char *av[1];
	int error;

	assert(image != NULL);
	assert(dir != NULL);
	assert(root != NULL);
	if (fsopts->offset != 0)
		errx(1, "hammer2: an offset in the image is not supported");
	hammer2_algos(h2_opt);
	hammer2_size(root, fsopts);

	printf("Creating `%s'\n", image);
	fsopts->fd = open(image, O_RDWR | O_CREAT | O_TRUNC, 0666);
	if (fsopts->fd < 0 || ftruncate(fsopts->fd, fsopts->size) != 0)
		err(1, "%s", image);
	close(fsopts->fd);
	/* as newfs_hammer2 -L label image */
	hammer2_mkfs_init(&opt);
	opt.Label[opt.NLabels++] = estrdup(h2_opt->label);
	av[0] = estrdup(image);
	hammer2_mkfs(1, av, &opt);
	hammer2_mkfs_cleanup(&opt);
	free(av[0]);

	printf("Populating `%s'\n", image);
	fsopts->fd = open(image, O_RDWR);
	if (fsopts->fd < 0)
		err(1, "%s", image);
	/* hammer2 takes a relative device path as one in /dev */
	if (realpath(image, devpath) == NULL)
		err(1, "%s", image);
	if (stampst.st_ino != 0) {
		stamp.tv_sec = stampst.st_mtime;
		stamp.tv_nsec = 0;
	}
	error = h2fs_mount(devpath, fsopts->fd, fsopts->size, h2_opt->label,
	    stampst.st_ino != 0 ? &stamp : NULL);
	if (error != 0)
		errc(1, error, "mount %s@%s", image, h2_opt->label);
	if ((error = h2fs_root(&rootnode)) != 0)
		errc(1, error, "root of %s", image);
	if (h2_opt->comp_algo >= 0 || h2_opt->check_algo >= 0) {
		error = h2fs_setalgo(rootnode, h2_opt->comp_algo,
		    h2_opt->check_algo);
		if (error != 0)
			errc(1, error, "compression and check");
	}
	hammer2_populate(dir, rootnode, root, fsopts);
	hammer2_release_links(dir, root);
	/* the root's own attributes, from its "." */
	if ((error = hammer2_setattr(rootnode, &root->inode->st, dir,
	    true)) != 0)
		errc(1, error, "attributes of the root");
	h2fs_release(rootnode);
	if ((error = h2fs_sync(1)) != 0)
		errc(1, error, "sync");
	if ((error = h2fs_unmount()) != 0)
		errc(1, error, "unmount");
	close(fsopts->fd);
	printf("Image `%s' complete\n", image);
}
