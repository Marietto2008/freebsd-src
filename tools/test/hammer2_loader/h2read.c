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
 * h2read: the loader's HAMMER2 reader (stand/libsa/hammer2/hammer2.c) built
 * on the host, to check it against what the kernel reads.
 *
 *   h2read [-o offset] image info
 *   h2read [-o offset] image cat  pfs path
 *   h2read [-o offset] image walk pfs [path]
 *   h2read [-o offset] image methods pfs [path]
 *
 * walk prints, for every object under path, without following symbolic
 * links: "F <sha256> <size> <path>", "L <target> <path>", "D <path>" or
 * "O <type> <path>".  methods walks the same way and then prints how many
 * blocks of each type were verified with each compression and check method.
 */

#define	H2_HOST
#include "hammer2.c"

#include <err.h>
#include <fcntl.h>
#include <inttypes.h>
#include <unistd.h>

struct img {
	int		fd;
	uint64_t	base;
};

static int
img_read(void *arg, uint64_t off, void *buf, size_t len)
{
	struct img *im = arg;
	ssize_t n;

	n = pread(im->fd, buf, len, (off_t)(im->base + off));
	return (n == (ssize_t)len ? 0 : EIO);
}

static int
pfs_print(void *arg, const char *name)
{
	printf("pfs %s\n", name);
	return (0);
}

static int errors;

static void
walk(struct h2_pfs *p, struct h2_inode *dir, const char *path)
{
	struct h2_inode *ino;
	char name[HAMMER2_INODE_MAXNAME + 1], *sub, *buf;
	hammer2_tid_t inum;
	uint64_t cookie, off;
	size_t len, n;
	uint8_t dtype;
	int error;

	ino = malloc(sizeof(*ino));
	buf = malloc(HAMMER2_PBUFSIZE);
	if (ino == NULL || buf == NULL)
		err(1, "malloc");
	cookie = 0;
	for (;;) {
		error = h2_readdir(p, dir, &cookie, name, &len, &dtype, &inum);
		if (error == ENOENT)
			break;
		if (error != 0) {
			printf("E readdir %d %s\n", error, path);
			errors++;
			break;
		}
		if (asprintf(&sub, "%s/%s", path, name) < 0)
			err(1, "asprintf");
		error = h2_inum(p, inum, ino);
		if (error != 0) {
			printf("E inode %d %s\n", error, sub);
			errors++;
			free(sub);
			continue;
		}
		switch (ino->ip.meta.type) {
		case HAMMER2_OBJTYPE_DIRECTORY:
			printf("D %s\n", sub);
			walk(p, ino, sub);
			break;
		case HAMMER2_OBJTYPE_REGFILE: {
			SHA256_CTX ctx;
			char hex[65];

			SHA256_Init(&ctx);
			for (off = 0; off < ino->ip.meta.size; off += n) {
				error = h2_read(p->p_vol, ino, off, buf,
				    HAMMER2_PBUFSIZE, &n);
				if (error != 0 || n == 0)
					break;
				SHA256_Update(&ctx, buf, n);
			}
			if (error != 0 || off != ino->ip.meta.size) {
				printf("E read %d %s\n", error, sub);
				errors++;
				break;
			}
			SHA256_End(&ctx, hex);
			printf("F %s %" PRIu64 " %s\n", hex,
			    (uint64_t)ino->ip.meta.size, sub);
			break;
		}
		case HAMMER2_OBJTYPE_SOFTLINK:
			if (ino->ip.meta.size >= HAMMER2_PBUFSIZE) {
				printf("E link %s\n", sub);
				errors++;
				break;
			}
			error = h2_read(p->p_vol, ino, 0, buf,
			    (size_t)ino->ip.meta.size, &n);
			if (error != 0) {
				printf("E link %d %s\n", error, sub);
				errors++;
				break;
			}
			buf[n] = '\0';
			printf("L %s %s\n", buf, sub);
			break;
		default:
			printf("O %d %s\n", ino->ip.meta.type, sub);
			break;
		}
		free(sub);
	}
	free(ino);
	free(buf);
}

/* "B <data_off> <key> <keybits> <methods> <path>" for every data block. */
static int
bmap_level(struct h2_vol *v, const hammer2_blockref_t *base, int count,
    const char *path, int depth)
{
	struct h2_cent *c;
	int i, error;

	for (i = 0; i < count; i++) {
		const hammer2_blockref_t *b = &base[i];

		switch (b->type) {
		case HAMMER2_BREF_TYPE_DATA:
			printf("B %016jx %016jx %d %02x %s\n",
			    (uintmax_t)b->data_off, (uintmax_t)b->key,
			    b->keybits, b->methods, path);
			break;
		case HAMMER2_BREF_TYPE_INDIRECT:
			error = h2_block(v, b, &c);
			if (error != 0)
				return (error);
			error = bmap_level(v, (const hammer2_blockref_t *)c->c_buf,
			    (int)(c->c_len / sizeof(hammer2_blockref_t)), path,
			    depth + 1);
			h2_unpin(c);
			if (error != 0)
				return (error);
			break;
		}
	}
	return (0);
}

static void
bmap_tree(struct h2_pfs *p, struct h2_inode *dir, const char *path)
{
	struct h2_inode *ino;
	char name[HAMMER2_INODE_MAXNAME + 1], *sub;
	hammer2_tid_t inum;
	uint64_t cookie;
	size_t len;
	uint8_t dtype;

	ino = malloc(sizeof(*ino));
	cookie = 0;
	while (h2_readdir(p, dir, &cookie, name, &len, &dtype, &inum) == 0) {
		if (asprintf(&sub, "%s/%s", path, name) < 0)
			err(1, "asprintf");
		if (h2_inum(p, inum, ino) == 0) {
			if (ino->ip.meta.type == HAMMER2_OBJTYPE_DIRECTORY)
				bmap_tree(p, ino, sub);
			else if (ino->ip.meta.type == HAMMER2_OBJTYPE_REGFILE &&
			    h2_inode_blockset(ino) != NULL)
				(void)bmap_level(p->p_vol,
				    h2_inode_blockset(ino), HAMMER2_SET_COUNT,
				    sub, 0);
		}
		free(sub);
	}
	free(ino);
}

static const char *
comp_name(int c)
{
	static const char *n[] = { "none", "autozero", "lz4", "zlib" };

	return (c < 4 ? n[c] : "?");
}

static const char *
check_name(int c)
{
	static const char *n[] = { "none", "disabled", "crc32", "xxhash64",
	    "sha192", "freemap" };

	return (c < 6 ? n[c] : "?");
}

static void
trace_block(const hammer2_blockref_t *b)
{
	printf("P %016jx %d %d\n", (uintmax_t)h2_boff(b), 1 << h2_bradix(b),
	    b->type);
}

static void
usage(void)
{
	fprintf(stderr, "usage: h2read [-o offset] image info|cat|walk|methods "
	    "[pfs [path]]\n");
	exit(2);
}

int
main(int argc, char **argv)
{
	struct h2_vol vol;
	struct h2_pfs pfs;
	struct h2_inode ino;
	struct img im;
	struct stat st;
	char fsid[40], *buf;
	const char *cmd, *path;
	uint64_t off;
	size_t n;
	int ch, error, t, m;

	im.base = 0;
	while ((ch = getopt(argc, argv, "o:")) != -1) {
		switch (ch) {
		case 'o':
			im.base = strtoull(optarg, NULL, 0);
			break;
		default:
			usage();
		}
	}
	argc -= optind;
	argv += optind;
	if (argc < 2)
		usage();
	im.fd = open(argv[0], O_RDONLY);
	if (im.fd < 0 || fstat(im.fd, &st) != 0)
		err(1, "%s", argv[0]);
	cmd = argv[1];
	error = h2_vol_init(&vol, img_read, &im, (uint64_t)st.st_size - im.base,
	    true, argv[0]);
	if (error != 0)
		errc(1, error, "%s: no usable HAMMER2 volume", argv[0]);
	if (strcmp(cmd, "info") == 0) {
		hammer2_format_fsid(&vol.v_fsid, fsid, sizeof(fsid));
		printf("version %u fsid %s header %d mirror_tid %016jx "
		    "size %ju\n", vol.v_version, fsid, vol.v_zone,
		    (uintmax_t)vol.v_mirror_tid, (uintmax_t)vol.v_volsize);
		error = h2_pfs_foreach(&vol, pfs_print, NULL);
		if (error != 0)
			errc(1, error, "PFS list");
		return (0);
	}
	if (argc < 3)
		usage();
	error = h2_pfs_open(&vol, argv[2], &pfs);
	if (error != 0)
		errc(1, error, "PFS %s", argv[2]);
	path = argc > 3 ? argv[3] : "/";
	error = h2_resolve(&pfs, path, &ino);
	if (error != 0)
		errc(1, error, "%s", path);
	if (strcmp(cmd, "cat") == 0) {
		buf = malloc(HAMMER2_PBUFSIZE);
		for (off = 0; off < ino.ip.meta.size; off += n) {
			error = h2_read(&vol, &ino, off, buf, HAMMER2_PBUFSIZE,
			    &n);
			if (error != 0)
				errc(1, error, "read at %ju", (uintmax_t)off);
			if (n == 0)
				break;
			fwrite(buf, 1, n, stdout);
		}
		return (0);
	}
	if (strcmp(cmd, "bmap") == 0) {
		bmap_tree(&pfs, &ino, strcmp(path, "/") == 0 ? "" : path);
		return (0);
	}
	if (strcmp(cmd, "blocks") == 0) {
		/* every block a walk reads: "P <offset> <bytes> <type>" */
		h2_host_trace = trace_block;
		walk(&pfs, &ino, strcmp(path, "/") == 0 ? "" : path);
		return (0);
	}
	if (strcmp(cmd, "walk") == 0 || strcmp(cmd, "methods") == 0) {
		walk(&pfs, &ino, strcmp(path, "/") == 0 ? "" : path);
		if (strcmp(cmd, "methods") == 0) {
			for (t = 0; t < 8; t++)
				for (m = 0; m < 256; m++)
					if (h2_host_seen[t][m] != 0)
						printf("M type %d comp %s check "
						    "%s blocks %lu\n", t,
						    comp_name(HAMMER2_DEC_COMP(m)),
						    check_name(
						    HAMMER2_DEC_CHECK(m)),
						    h2_host_seen[t][m]);
		}
		printf("errors %d\n", errors);
		return (errors != 0);
	}
	usage();
	return (2);
}
