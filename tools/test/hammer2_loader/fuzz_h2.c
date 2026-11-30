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
 * libFuzzer harness for the loader's HAMMER2 reader.
 *
 * H2FUZZ_IMG names a small reference image.  Each input is a list of
 * patches, "4-byte offset, 1-byte length, data", applied to the image as it
 * is read.  On the patched image the harness does what the loader does:
 * pick the volume header, list the PFSes, open each, resolve paths (with
 * symbolic links), read directories and files.  Every step may fail; none
 * may crash, hang or touch memory it does not own.
 */

#define	H2_HOST
#include "hammer2.c"

#include <sys/param.h>
#include <err.h>
#include <fcntl.h>
#include <unistd.h>

#define	MAXPATCH	64
#define	MAXPFS		8
#define	BUDGET		800	/* directory entries visited per input */
#define	READMAX		(1024 * 1024)

struct patch {
	uint64_t	off;
	size_t		len;
	const uint8_t	*data;
};

static uint8_t *base;
static size_t basesz;
static struct patch patches[MAXPATCH];
static int npatches;
static int budget;
static char *rbuf;

static int
fz_read(void *arg, uint64_t off, void *buf, size_t len)
{
	uint64_t s, e;
	int i;

	if (off > basesz || len > basesz - off)
		return (EIO);
	memcpy(buf, base + off, len);
	for (i = 0; i < npatches; i++) {
		s = MAX(off, patches[i].off);
		e = MIN(off + len, patches[i].off + patches[i].len);
		if (s < e)
			memcpy((char *)buf + (s - off),
			    patches[i].data + (s - patches[i].off), e - s);
	}
	return (0);
}

struct pfslist {
	int	n;
	char	name[MAXPFS][HAMMER2_INODE_MAXNAME + 1];
};

static int
fz_pfs(void *arg, const char *name)
{
	struct pfslist *pl = arg;

	if (pl->n >= MAXPFS)
		return (1);
	strlcpy(pl->name[pl->n++], name, sizeof(pl->name[0]));
	return (0);
}

static void
fz_file(struct h2_pfs *p, const struct h2_inode *ino)
{
	uint64_t off;
	size_t n;

	for (off = 0; off < ino->ip.meta.size && off < READMAX; off += n) {
		if (h2_read(p->p_vol, ino, off, rbuf, HAMMER2_PBUFSIZE,
		    &n) != 0 || n == 0)
			break;
	}
}

static void
fz_walk(struct h2_pfs *p, const struct h2_inode *dir, int depth)
{
	struct h2_inode *ino;
	char name[HAMMER2_INODE_MAXNAME + 1];
	hammer2_tid_t inum;
	uint64_t cookie;
	size_t len;
	uint8_t dtype;

	if (depth > 12)
		return;
	ino = malloc(sizeof(*ino));
	cookie = 0;
	while (budget-- > 0 &&
	    h2_readdir(p, dir, &cookie, name, &len, &dtype, &inum) == 0) {
		if (h2_inum(p, inum, ino) != 0)
			continue;
		if (ino->ip.meta.type == HAMMER2_OBJTYPE_DIRECTORY)
			fz_walk(p, ino, depth + 1);
		else
			fz_file(p, ino);
	}
	free(ino);
}

static const char *paths[] = {
	"/comp-lz4/testo", "/comp-zlib/testo", "/comp-none/casuale-70000",
	"/comp-lz4/l1", "/comp-lz4/l4", "/comp-lz4/l3", "/comp-zlib/a/b/l2",
	"/comp-none/../comp-lz4/./testo", "/comp-lz4/a/b/c/d/e/f/g/h/file",
	"/comp-none/sparso", "/nonexistent/x", "/comp-lz4/testo/x",
};

int LLVMFuzzerInitialize(int *argc, char ***argv);
int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size);

int
LLVMFuzzerInitialize(int *argc, char ***argv)
{
	const char *img;
	struct stat st;
	int fd;

	img = getenv("H2FUZZ_IMG");
	if (img == NULL)
		errx(1, "set H2FUZZ_IMG to a reference image");
	fd = open(img, O_RDONLY);
	if (fd < 0 || fstat(fd, &st) != 0)
		err(1, "%s", img);
	basesz = st.st_size;
	base = malloc(basesz);
	if (base == NULL || pread(fd, base, basesz, 0) != (ssize_t)basesz)
		err(1, "%s", img);
	close(fd);
	rbuf = malloc(HAMMER2_PBUFSIZE);
	return (0);
}

int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	struct h2_vol vol;
	struct h2_pfs pfs;
	struct h2_inode *ino;
	struct pfslist pl;
	uint32_t o;
	size_t i, len;
	int k;

	/* parse the patches */
	npatches = 0;
	for (i = 0; i + 5 <= size && npatches < MAXPATCH; i += 5 + len) {
		memcpy(&o, data + i, 4);
		len = (data[i + 4] % 64) + 1;
		if (i + 5 + len > size)
			len = size - i - 5;
		if (len == 0)
			break;
		/* top bit: offset in 64-byte units, to reach the whole image */
		if (o & 0x80000000U)
			patches[npatches].off = (uint64_t)(o & 0x7fffffffU) %
			    (basesz / 64) * 64;
		else
			patches[npatches].off = o % basesz;
		if (patches[npatches].off + len > basesz)
			len = basesz - patches[npatches].off;
		patches[npatches].len = len;
		patches[npatches].data = data + i + 5;
		npatches++;
	}

	if (h2_vol_init(&vol, fz_read, NULL, basesz, false, "fuzz") != 0) {
		h2_vol_fini(&vol);
		return (0);
	}
	memset(&pl, 0, sizeof(pl));
	(void)h2_pfs_foreach(&vol, fz_pfs, &pl);
	ino = malloc(sizeof(*ino));
	budget = BUDGET;
	for (k = 0; k < pl.n; k++) {
		if (h2_pfs_open(&vol, pl.name[k], &pfs) != 0)
			continue;
		for (i = 0; i < nitems(paths); i++)
			if (h2_resolve(&pfs, paths[i], ino) == 0)
				fz_file(&pfs, ino);
		fz_walk(&pfs, &pfs.p_root, 0);
	}
	free(ino);
	h2_vol_fini(&vol);
	return (0);
}
