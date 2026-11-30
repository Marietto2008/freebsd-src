/*-
 * SPDX-License-Identifier: BSD-3-Clause
 *
 * Copyright (c) 2011-2013 The DragonFly Project.  All rights reserved.
 * Copyright (c) 2026 Marietto
 *
 * This code is derived from software contributed to The DragonFly Project
 * by Matthew Dillon <dillon@dragonflybsd.org>
 * by Venkatesh Srinivas <vsrinivas@dragonflybsd.org>
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions
 * are met:
 *
 * 1. Redistributions of source code must retain the above copyright
 *    notice, this list of conditions and the following disclaimer.
 * 2. Redistributions in binary form must reproduce the above copyright
 *    notice, this list of conditions and the following disclaimer in
 *    the documentation and/or other materials provided with the
 *    distribution.
 * 3. Neither the name of The DragonFly Project nor the names of its
 *    contributors may be used to endorse or promote products derived
 *    from this software without specific, prior written permission.
 *
 * THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
 * ``AS IS'' AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
 * LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS
 * FOR A PARTICULAR PURPOSE ARE DISCLAIMED.  IN NO EVENT SHALL THE
 * COPYRIGHT HOLDERS OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT,
 * INCIDENTAL, SPECIAL, EXEMPLARY OR CONSEQUENTIAL DAMAGES (INCLUDING,
 * BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
 * LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED
 * AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
 * OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT
 * OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF
 * SUCH DAMAGE.
 */

/*
 * Read-only HAMMER2 for the loader.
 *
 * The directory hash and the key-range lookup over a set of blockrefs come
 * from DragonFly's stand/lib/hammer2.c.  Everything a block goes through on
 * its way to a caller is in h2_block(): bounds, the check code of its
 * blockref and, for file data, decompression.  A block whose check code does
 * not match, or that does not decompress, is EIO: the loader never hands out
 * unverified bytes of a checked block.
 *
 * The same file builds three ways: in libsa (LIBSTAND, the default), on the
 * host for the reader test suite (H2_HOST) and, on the host, for fuzzing.
 */

#ifdef H2_HOST
#include <sys/types.h>
#include <sys/stat.h>
#include <sys/uuid.h>
#include <dirent.h>
#include <errno.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sha256.h>
#include <zlib.h>
#else
#include <sys/param.h>
#include <sys/disk.h>
#include <sys/queue.h>
#include <sys/stat.h>
#include <sys/uuid.h>
#include <stand.h>
#include <bootstrap.h>
#include <crypto/sha2/sha256.h>
#include <zlib.h>
#endif

#include <fs/hammer2/hammer2_disk.h>
#include <fs/hammer2/hammer2_lz4.h>
#include <fs/hammer2/hammer2_xxhash.h>

#include "libhammer2.h"

#ifdef H2_HOST
uint32_t iscsi_crc32(const void *buf, size_t size);	/* sys/libkern/icrc32.c */
#else
#include <sys/gsb_crc32.h>
#endif

#define	H2_CACHE_SIZE	32	/* verified blocks kept per volume */
#define	H2_MAXDEPTH	24	/* nested indirect blocks under one blockset */
#define	H2_MAXSYMLINKS	32
#define	H2_MAXPATH	1024

#ifndef nitems
#define	nitems(x)	(sizeof((x)) / sizeof((x)[0]))
#endif

#ifdef H2_HOST
/* blocks verified and decoded, by blockref type and methods */
static unsigned long h2_host_seen[8][256];
/* if set, called for every block read from the media */
static void (*h2_host_trace)(const hammer2_blockref_t *);
#endif

struct h2_cent {
	hammer2_off_t	c_off;		/* data_off of the block, 0 if empty */
	uint8_t		c_type;
	uint8_t		c_methods;
	uint8_t		c_keybits;
	char		c_check[64];	/* check field it was verified with */
	int		c_pin;
	uint32_t	c_lru;
	size_t		c_len;		/* valid bytes in c_buf */
	char		*c_buf;		/* HAMMER2_PBUFSIZE bytes */
};

struct h2_inode {
	hammer2_blockref_t	bref;
	hammer2_inode_data_t	ip;
};

struct h2_vol {
	h2_read_t	*v_read;
	void		*v_arg;
	uint64_t	v_mediasize;	/* 0 if unknown */
	uint64_t	v_volsize;	/* volu_size of the chosen header */
	int		v_zone;
	uint32_t	v_version;
	hammer2_tid_t	v_mirror_tid;
	struct uuid	v_fsid;
	hammer2_blockset_t v_sroot;
	struct h2_cent	v_cache[H2_CACHE_SIZE];
	uint32_t	v_lru;
	char		*v_raw;		/* compressed data before decoding */
};

/*
 * Helpers
 */
static hammer2_off_t
h2_boff(const hammer2_blockref_t *bref)
{
	return (bref->data_off & ~HAMMER2_OFF_MASK_RADIX);
}

static int
h2_bradix(const hammer2_blockref_t *bref)
{
	return ((int)(bref->data_off & HAMMER2_OFF_MASK_RADIX));
}

/* Last key covered by bref, without overflowing for keybits >= 64. */
static hammer2_key_t
h2_kend(const hammer2_blockref_t *bref)
{
	if (bref->keybits >= 64)
		return (HAMMER2_KEY_MAX);
	return (bref->key + (((hammer2_key_t)1 << bref->keybits) - 1));
}

/*
 * Key after everything bref covers, for scans that go on past a leaf:
 * false at the end of the key space.  A leaf found for [kbeg, kend] may
 * start before kbeg (keybits > 0 on corrupt media), so bref->key + 1
 * would not always move forward.
 */
static bool
h2_next(const hammer2_blockref_t *bref, hammer2_key_t *key)
{
	hammer2_key_t e = h2_kend(bref);

	if (e == HAMMER2_KEY_MAX || e < *key)
		return (false);
	*key = e + 1;
	return (true);
}

static uint32_t
h2_crc(const void *buf, size_t size)
{
#ifdef H2_HOST
	return (iscsi_crc32(buf, size));
#else
	/*
	 * iscsi_crc32() of sys/libkern/icrc32.c, which libsa cannot link
	 * (its user-space build brings a second copy of the CRC32C tables
	 * libsa already has from gsb_crc32.c).
	 */
	return (~calculate_crc32c(~0U, buf, size));
#endif
}

static hammer2_key_t
h2_dirhash(const unsigned char *name, size_t len)
{
	const unsigned char *aname = name;
	uint32_t crcx;
	uint64_t key;
	size_t i, j;

	key = 0;

	/* m32 */
	crcx = 0;
	for (i = j = 0; i < len; ++i) {
		if (aname[i] == '.' || aname[i] == '-' || aname[i] == '_' ||
		    aname[i] == '~') {
			if (i != j)
				crcx += h2_crc(aname + j, i - j);
			j = i + 1;
		}
	}
	if (i != j)
		crcx += h2_crc(aname + j, i - j);

	/*
	 * The directory hash utilizes the top 32 bits of the 64-bit key.
	 * Bit 63 must be set to 1.
	 */
	crcx |= 0x80000000U;
	key |= (uint64_t)crcx << 32;

	/* l16 - crc of entire filename */
	crcx = h2_crc(aname, len);
	crcx = crcx ^ (crcx << 16);
	key |= crcx & 0xFFFF0000U;

	/* Set bit 15, see HAMMER2_DIRHASH_VISIBLE. */
	key |= 0x8000U;

	return (key);
}

/*
 * Volume headers
 */

/* All three CRCs of the header copy in buf (HAMMER2_VOLUME_BYTES). */
static bool
h2_volhdr_ok(const char *buf)
{
	const hammer2_volume_data_t *vd = (const hammer2_volume_data_t *)buf;

	if (vd->magic != HAMMER2_VOLUME_ID_HBO)
		return (false);
	if (vd->icrc_sects[HAMMER2_VOL_ICRC_SECT0] !=
	    h2_crc(buf + HAMMER2_VOLUME_ICRC0_OFF, HAMMER2_VOLUME_ICRC0_SIZE))
		return (false);
	if (vd->icrc_sects[HAMMER2_VOL_ICRC_SECT1] !=
	    h2_crc(buf + HAMMER2_VOLUME_ICRC1_OFF, HAMMER2_VOLUME_ICRC1_SIZE))
		return (false);
	if (vd->icrc_volheader !=
	    h2_crc(buf + HAMMER2_VOLUME_ICRCVH_OFF, HAMMER2_VOLUME_ICRCVH_SIZE))
		return (false);
	return (true);
}

/*
 * Pick the valid header copy with the highest mirror_tid, as the kernel does
 * (hammer2_read_volume_header()), and refuse what the loader cannot boot.
 */
static int
h2_vol_init(struct h2_vol *v, h2_read_t *rd, void *arg, uint64_t mediasize,
    bool verbose, const char *name)
{
	hammer2_volume_data_t *vd;
	char *buf;
	int i, best;

	memset(v, 0, sizeof(*v));
	v->v_read = rd;
	v->v_arg = arg;
	v->v_mediasize = mediasize;
	v->v_zone = -1;
	buf = malloc(HAMMER2_VOLUME_BYTES);
	if (buf == NULL)
		return (ENOMEM);
	vd = (hammer2_volume_data_t *)buf;
	best = -1;
	for (i = 0; i < HAMMER2_NUM_VOLHDRS; ++i) {
		uint64_t off = (uint64_t)i * HAMMER2_ZONE_BYTES64;

		if (mediasize != 0 && off + HAMMER2_VOLUME_BYTES > mediasize)
			break;
		if (rd(arg, off, buf, HAMMER2_VOLUME_BYTES) != 0)
			continue;
		if (!h2_volhdr_ok(buf))
			continue;
		if (best >= 0 && vd->mirror_tid <= v->v_mirror_tid)
			continue;
		best = i;
		v->v_zone = i;
		v->v_mirror_tid = vd->mirror_tid;
		v->v_version = vd->version;
		v->v_volsize = vd->volu_size;
		v->v_fsid = vd->fsid;
		v->v_sroot = vd->sroot_blockset;
		/* single volume: v1 headers say 0, v2 and later say 1 */
		if (vd->volu_id != 0 || (vd->version <
		    HAMMER2_VOL_VERSION_MULTI_VOLUMES ? vd->nvolumes != 0 :
		    vd->nvolumes != 1)) {
			if (verbose)
				printf("hammer2: %s: %d volumes; the loader "
				    "reads single-volume HAMMER2 only\n", name,
				    vd->version < HAMMER2_VOL_VERSION_MULTI_VOLUMES ?
				    1 : vd->nvolumes);
			free(buf);
			return (EOPNOTSUPP);
		}
	}
	free(buf);
	if (best < 0)
		return (ENXIO);
	if (v->v_version < HAMMER2_VOL_VERSION_MIN ||
	    v->v_version >= HAMMER2_VOL_VERSION_WIP) {
		if (verbose)
			printf("hammer2: %s: volume version %u not supported\n",
			    name, v->v_version);
		return (EOPNOTSUPP);
	}
	if (mediasize != 0 && (v->v_volsize == 0 || v->v_volsize > mediasize))
		v->v_volsize = mediasize;
	v->v_raw = malloc(HAMMER2_PBUFSIZE);
	if (v->v_raw == NULL)
		return (ENOMEM);
	return (0);
}

static void
h2_vol_fini(struct h2_vol *v)
{
	size_t i;

	for (i = 0; i < nitems(v->v_cache); ++i)
		free(v->v_cache[i].c_buf);
	free(v->v_raw);
	memset(v, 0, sizeof(*v));
}

/*
 * Blocks
 */

static int
h2_check(const hammer2_blockref_t *bref, const void *data, size_t bytes)
{
	switch (HAMMER2_DEC_CHECK(bref->methods)) {
	case HAMMER2_CHECK_NONE:
	case HAMMER2_CHECK_DISABLED:
		return (0);
	case HAMMER2_CHECK_ISCSI32:
		if (bref->check.iscsi32.value == h2_crc(data, bytes))
			return (0);
		break;
	case HAMMER2_CHECK_XXHASH64:
		if (bref->check.xxhash64.value ==
		    XXH64(data, bytes, XXH_HAMMER2_SEED))
			return (0);
		break;
	case HAMMER2_CHECK_SHA192: {
		SHA256_CTX ctx;
		union {
			uint8_t digest[32];
			uint64_t digest64[4];
		} u;

		SHA256_Init(&ctx);
		SHA256_Update(&ctx, data, bytes);
		SHA256_Final(u.digest, &ctx);
		u.digest64[2] ^= u.digest64[3];
		if (memcmp(u.digest, bref->check.sha192.data,
		    sizeof(bref->check.sha192.data)) == 0)
			return (0);
		break;
	}
	default:
		/* FREEMAP and unknown methods are not valid here. */
		break;
	}
	return (EIO);
}

static int
h2_lz4(const char *src, size_t srclen, char *dst, size_t dstlen)
{
	int32_t csize;
	int r;

	if (srclen < sizeof(csize))
		return (EIO);
	memcpy(&csize, src, sizeof(csize));
	if (csize <= 0 || (size_t)csize > srclen - sizeof(csize))
		return (EIO);
	r = LZ4_decompress_safe(__DECONST(char *, src + sizeof(csize)), dst,
	    csize, (int)dstlen);
	if (r < 0 || (size_t)r > dstlen)
		return (EIO);
	memset(dst + r, 0, dstlen - r);
	return (0);
}

static int
h2_zlib(const char *src, size_t srclen, char *dst, size_t dstlen)
{
	z_stream z;
	int r;

	memset(&z, 0, sizeof(z));
	if (inflateInit(&z) != Z_OK)
		return (EIO);
	z.next_in = (Bytef *)__DECONST(char *, src);
	z.avail_in = srclen;
	z.next_out = (Bytef *)dst;
	z.avail_out = dstlen;
	r = inflate(&z, Z_FINISH);
	if (r != Z_STREAM_END) {
		inflateEnd(&z);
		return (EIO);
	}
	memset(dst + (dstlen - z.avail_out), 0, z.avail_out);
	inflateEnd(&z);
	return (0);
}

static void
h2_unpin(struct h2_cent *c)
{
	if (c != NULL && c->c_pin > 0)
		c->c_pin--;
}

/*
 * Return the verified (and for file data decompressed) content of the block
 * bref points to, pinned in the cache: release it with h2_unpin().  For a
 * DATA block, c_len is its logical size and the content is zero-filled past
 * what is on the media.  A blockref without media data (radix 0) is EIO
 * here: callers that allow it (sparse data) check for it first.
 */
static int
h2_block(struct h2_vol *v, const hammer2_blockref_t *bref, struct h2_cent **cp)
{
	struct h2_cent *c, *victim;
	hammer2_off_t off;
	size_t pbytes, lbytes, i;
	int radix, comp, error;
	char *dst;

	*cp = NULL;
	radix = h2_bradix(bref);
	if (radix < HAMMER2_RADIX_MIN || radix > HAMMER2_RADIX_MAX)
		return (EIO);
	pbytes = (size_t)1 << radix;
	off = h2_boff(bref);
	if (off < HAMMER2_ZONE_SEG || off + pbytes < off ||
	    off + pbytes > v->v_volsize)
		return (EIO);
	lbytes = pbytes;
	comp = HAMMER2_COMP_NONE;
	switch (bref->type) {
	case HAMMER2_BREF_TYPE_DATA:
		if (bref->keybits < HAMMER2_RADIX_MIN ||
		    bref->keybits > HAMMER2_RADIX_MAX)
			return (EIO);
		lbytes = (size_t)1 << bref->keybits;
		comp = HAMMER2_DEC_COMP(bref->methods);
		if (comp == HAMMER2_COMP_AUTOZERO)
			comp = HAMMER2_COMP_NONE;
		if (comp == HAMMER2_COMP_NONE && pbytes > lbytes)
			return (EIO);
		if (comp != HAMMER2_COMP_NONE && comp != HAMMER2_COMP_LZ4 &&
		    comp != HAMMER2_COMP_ZLIB)
			return (EIO);
		break;
	case HAMMER2_BREF_TYPE_INODE:
		if (pbytes < sizeof(hammer2_inode_data_t))
			return (EIO);
		break;
	case HAMMER2_BREF_TYPE_INDIRECT:
	case HAMMER2_BREF_TYPE_DIRENT:	/* name longer than check.buf */
		/* the kernel never compresses meta-data */
		break;
	default:
		return (EIO);
	}

	victim = NULL;
	for (i = 0; i < nitems(v->v_cache); ++i) {
		c = &v->v_cache[i];
		/*
		 * A hit needs the same block, decoded the same way and
		 * verified against the same check field: the check code
		 * comes from the parent, so another parent pointing here
		 * with another code gets the block read and verified again.
		 */
		if (c->c_off != 0 && c->c_off == bref->data_off &&
		    c->c_type == bref->type && c->c_methods == bref->methods &&
		    c->c_keybits == bref->keybits &&
		    memcmp(c->c_check, bref->check.buf, sizeof(c->c_check)) == 0)
			goto hit;
		if (c->c_pin == 0 && (victim == NULL ||
		    (victim->c_off != 0 && (c->c_off == 0 ||
		    c->c_lru < victim->c_lru))))
			victim = c;
	}
	if (victim == NULL)
		return (EIO);	/* all pinned: deeper than H2_MAXDEPTH */
	c = victim;
	c->c_off = 0;
	if (c->c_buf == NULL) {
		c->c_buf = malloc(HAMMER2_PBUFSIZE);
		if (c->c_buf == NULL)
			return (ENOMEM);
	}
	dst = comp == HAMMER2_COMP_NONE ? c->c_buf : v->v_raw;
	error = v->v_read(v->v_arg, off, dst, pbytes);
	if (error != 0)
		return (EIO);
	if (h2_check(bref, dst, pbytes) != 0)
		return (EIO);
	switch (comp) {
	case HAMMER2_COMP_NONE:
		if (pbytes < lbytes)
			memset(c->c_buf + pbytes, 0, lbytes - pbytes);
		break;
	case HAMMER2_COMP_LZ4:
		if (h2_lz4(dst, pbytes, c->c_buf, lbytes) != 0)
			return (EIO);
		break;
	case HAMMER2_COMP_ZLIB:
		if (h2_zlib(dst, pbytes, c->c_buf, lbytes) != 0)
			return (EIO);
		break;
	}
	c->c_off = bref->data_off;
	c->c_type = bref->type;
	c->c_methods = bref->methods;
	c->c_keybits = bref->keybits;
	memcpy(c->c_check, bref->check.buf, sizeof(c->c_check));
#ifdef H2_HOST
	h2_host_seen[bref->type & 7][bref->methods]++;
	if (h2_host_trace != NULL)
		h2_host_trace(bref);
#endif
	c->c_len = lbytes;
hit:
	c->c_lru = ++v->v_lru;
	c->c_pin++;
	*cp = c;
	return (0);
}

/*
 * Key lookup
 */

/*
 * Find, under the blockset or indirect block given by base[0..count), the
 * leaf (INODE, DIRENT or DATA blockref) with the lowest key in [kbeg, kend],
 * going down indirect blocks.  Returns 0 and the leaf in *out, ENOENT if
 * the range holds nothing, or an error.
 */
static int
h2_lookup(struct h2_vol *v, const hammer2_blockref_t *base, int count,
    hammer2_key_t kbeg, hammer2_key_t kend, hammer2_blockref_t *out,
    int depth)
{
	const hammer2_blockref_t *best;
	struct h2_cent *c;
	hammer2_key_t next;
	int i, error;

	if (depth > H2_MAXDEPTH)
		return (EIO);
	while (kbeg <= kend) {
		best = NULL;
		for (i = 0; i < count; ++i) {
			const hammer2_blockref_t *b = &base[i];

			if (b->type == HAMMER2_BREF_TYPE_EMPTY)
				continue;
			if (h2_kend(b) < kbeg || b->key > kend)
				continue;
			if (best == NULL || b->key < best->key)
				best = b;
		}
		if (best == NULL)
			return (ENOENT);
		switch (best->type) {
		case HAMMER2_BREF_TYPE_INODE:
		case HAMMER2_BREF_TYPE_DIRENT:
		case HAMMER2_BREF_TYPE_DATA:
			*out = *best;
			return (0);
		case HAMMER2_BREF_TYPE_INDIRECT:
			break;
		default:
			return (EIO);
		}
		error = h2_block(v, best, &c);
		if (error != 0)
			return (error);
		if (c->c_len % sizeof(hammer2_blockref_t) != 0) {
			h2_unpin(c);
			return (EIO);
		}
		error = h2_lookup(v, (const hammer2_blockref_t *)c->c_buf,
		    (int)(c->c_len / sizeof(hammer2_blockref_t)), kbeg, kend,
		    out, depth + 1);
		next = h2_kend(best);
		h2_unpin(c);
		if (error != ENOENT)
			return (error);
		/* nothing in that indirect block: continue past it */
		if (next == HAMMER2_KEY_MAX)
			return (ENOENT);
		if (next + 1 <= kbeg)
			return (EIO);	/* no progress: corrupt keys */
		kbeg = next + 1;
	}
	return (ENOENT);
}

static int
h2_inode_load(struct h2_vol *v, const hammer2_blockref_t *bref,
    struct h2_inode *ino)
{
	struct h2_cent *c;
	int error;

	if (bref->type != HAMMER2_BREF_TYPE_INODE)
		return (EIO);
	error = h2_block(v, bref, &c);
	if (error != 0)
		return (error);
	ino->bref = *bref;
	memcpy(&ino->ip, c->c_buf, sizeof(ino->ip));
	h2_unpin(c);
	if (ino->ip.meta.name_len > HAMMER2_INODE_MAXNAME)
		return (EIO);
	return (0);
}

/* Blockset under an inode, or NULL with embedded data. */
static const hammer2_blockref_t *
h2_inode_blockset(const struct h2_inode *ino)
{
	if (ino->ip.meta.op_flags & HAMMER2_OPFLAG_DIRECTDATA)
		return (NULL);
	return (ino->ip.u.blockset.blockref);
}

/*
 * PFS
 */

/* Super-root inode, under the volume header's blockset. */
static int
h2_sroot(struct h2_vol *v, struct h2_inode *sroot)
{
	hammer2_blockref_t bref;
	int error;

	error = h2_lookup(v, v->v_sroot.blockref, HAMMER2_SET_COUNT,
	    HAMMER2_SROOT_KEY, HAMMER2_SROOT_KEY, &bref, 0);
	if (error != 0)
		return (error == ENOENT ? EIO : error);
	return (h2_inode_load(v, &bref, sroot));
}

/* The PFS inode called name (the root directory of that PFS). */
static int
h2_pfs_lookup(struct h2_vol *v, const char *name, struct h2_inode *pfs)
{
	struct h2_inode sroot;
	const hammer2_blockref_t *bs;
	hammer2_blockref_t bref;
	hammer2_key_t key, kend;
	size_t len;
	int error;

	len = strlen(name);
	if (len == 0 || len > HAMMER2_INODE_MAXNAME)
		return (ENOENT);
	error = h2_sroot(v, &sroot);
	if (error != 0)
		return (error);
	bs = h2_inode_blockset(&sroot);
	if (bs == NULL)
		return (EIO);
	key = h2_dirhash((const unsigned char *)name, len);
	kend = key | HAMMER2_DIRHASH_LOMASK;
	while (key <= kend) {
		error = h2_lookup(v, bs, HAMMER2_SET_COUNT, key, kend, &bref,
		    0);
		if (error != 0)
			return (error);
		if (bref.type == HAMMER2_BREF_TYPE_INODE) {
			error = h2_inode_load(v, &bref, pfs);
			if (error != 0)
				return (error);
			if (pfs->ip.meta.name_len == len &&
			    memcmp(pfs->ip.filename, name, len) == 0)
				return (0);
		}
		if (!h2_next(&bref, &key))
			break;
	}
	return (ENOENT);
}

/*
 * Call fn for each PFS of the volume, in key order.  Stops at the first
 * non-zero return of fn and returns it.
 */
static int
h2_pfs_foreach(struct h2_vol *v, int (*fn)(void *, const char *), void *arg)
{
	struct h2_inode sroot, pfs;
	const hammer2_blockref_t *bs;
	hammer2_blockref_t bref;
	hammer2_key_t key;
	char name[HAMMER2_INODE_MAXNAME + 1];
	int error, n;

	error = h2_sroot(v, &sroot);
	if (error != 0)
		return (error);
	bs = h2_inode_blockset(&sroot);
	if (bs == NULL)
		return (EIO);
	key = HAMMER2_DIRHASH_VISIBLE;
	for (n = 0; n < 65536; ++n) {
		error = h2_lookup(v, bs, HAMMER2_SET_COUNT, key,
		    HAMMER2_KEY_MAX, &bref, 0);
		if (error == ENOENT)
			return (0);
		if (error != 0)
			return (error);
		if (bref.type == HAMMER2_BREF_TYPE_INODE) {
			error = h2_inode_load(v, &bref, &pfs);
			if (error != 0)
				return (error);
			memcpy(name, pfs.ip.filename, pfs.ip.meta.name_len);
			name[pfs.ip.meta.name_len] = '\0';
			error = fn(arg, name);
			if (error != 0)
				return (error);
		}
		if (!h2_next(&bref, &key))
			return (0);
	}
	return (EIO);
}

/*
 * Files and directories of a PFS
 */

struct h2_pfs {
	struct h2_vol	*p_vol;
	struct h2_inode	p_root;		/* PFS root inode = root directory */
};

/* Inode number inum of the PFS. */
static int
h2_inum(struct h2_pfs *p, hammer2_tid_t inum, struct h2_inode *ino)
{
	const hammer2_blockref_t *bs;
	hammer2_blockref_t bref;
	int error;

	if (inum == p->p_root.ip.meta.inum) {
		*ino = p->p_root;
		return (0);
	}
	bs = h2_inode_blockset(&p->p_root);
	if (bs == NULL)
		return (EIO);
	error = h2_lookup(p->p_vol, bs, HAMMER2_SET_COUNT, inum, inum, &bref,
	    0);
	if (error != 0)
		return (error == ENOENT ? EIO : error);
	if (bref.type != HAMMER2_BREF_TYPE_INODE || bref.key != inum)
		return (EIO);
	error = h2_inode_load(p->p_vol, &bref, ino);
	if (error == 0 && ino->ip.meta.inum != inum)
		error = EIO;
	return (error);
}

/*
 * Name of a directory entry: in the blockref up to its check area, else in
 * the data block it points to.
 */
static int
h2_dirent_name(struct h2_vol *v, const hammer2_blockref_t *bref, char *name,
    size_t *lenp)
{
	struct h2_cent *c;
	size_t len;
	int error;

	len = bref->embed.dirent.namlen;
	if (len == 0 || len > HAMMER2_INODE_MAXNAME)
		return (EIO);
	if (len <= sizeof(bref->check.buf)) {
		memcpy(name, bref->check.buf, len);
	} else {
		/*
		 * A longer name is in the block the dirent points to,
		 * checked like any other block (the check field then holds
		 * a check code, not the name).
		 */
		error = h2_block(v, bref, &c);
		if (error != 0)
			return (error);
		if (c->c_len < len) {
			h2_unpin(c);
			return (EIO);
		}
		memcpy(name, c->c_buf, len);
		h2_unpin(c);
	}
	name[len] = '\0';
	*lenp = len;
	return (0);
}

/*
 * Entry name[0..len) of directory dir.  On success *ino is its inode.
 */
static int
h2_dir_lookup(struct h2_pfs *p, const struct h2_inode *dir, const char *name,
    size_t len, struct h2_inode *ino)
{
	const hammer2_blockref_t *bs;
	hammer2_blockref_t bref;
	hammer2_key_t key, kend;
	char ename[HAMMER2_INODE_MAXNAME + 1];
	size_t elen;
	int error;

	if (dir->ip.meta.type != HAMMER2_OBJTYPE_DIRECTORY)
		return (ENOTDIR);
	if (len > HAMMER2_INODE_MAXNAME)
		return (ENAMETOOLONG);
	bs = h2_inode_blockset(dir);
	if (bs == NULL)
		return (ENOENT);
	key = h2_dirhash((const unsigned char *)name, len);
	kend = key | HAMMER2_DIRHASH_LOMASK;
	while (key <= kend) {
		error = h2_lookup(p->p_vol, bs, HAMMER2_SET_COUNT, key, kend,
		    &bref, 0);
		if (error != 0)
			return (error);
		switch (bref.type) {
		case HAMMER2_BREF_TYPE_DIRENT:
			if (bref.embed.dirent.namlen != len)
				break;
			error = h2_dirent_name(p->p_vol, &bref, ename, &elen);
			if (error != 0)
				return (error);
			if (memcmp(ename, name, len) != 0)
				break;
			return (h2_inum(p, bref.embed.dirent.inum, ino));
		case HAMMER2_BREF_TYPE_INODE:
			/* older layout: the inode is the entry */
			error = h2_inode_load(p->p_vol, &bref, ino);
			if (error != 0)
				return (error);
			if (ino->ip.meta.name_len == len &&
			    memcmp(ino->ip.filename, name, len) == 0)
				return (0);
			break;
		}
		if (!h2_next(&bref, &key))
			break;
	}
	return (ENOENT);
}

/*
 * Read file data: len bytes at off of ino into buf.  Holes and the part of a
 * logical block past the media data read as zeros.  Returns the number of
 * bytes read (less than len only at EOF) in *nread.
 */
static int
h2_read(struct h2_vol *v, const struct h2_inode *ino, uint64_t off, void *buf,
    size_t len, size_t *nread)
{
	const hammer2_blockref_t *bs;
	hammer2_blockref_t bref;
	struct h2_cent *c;
	uint64_t size, end, bend, skip;
	size_t n;
	char *dst = buf;
	int error;

	*nread = 0;
	size = ino->ip.meta.size;
	if (off >= size || len == 0)
		return (0);
	if (len > size - off)
		len = size - off;
	end = off + len;
	bs = h2_inode_blockset(ino);
	if (bs == NULL) {
		if (end > HAMMER2_EMBEDDED_BYTES)
			return (EIO);
		memcpy(dst, ino->ip.u.data + off, len);
		*nread = len;
		return (0);
	}
	while (off < end) {
		error = h2_lookup(v, bs, HAMMER2_SET_COUNT, off, end - 1, &bref,
		    0);
		if (error == ENOENT) {
			memset(dst, 0, end - off);
			*nread += end - off;
			return (0);
		}
		if (error != 0)
			return (error);
		if (bref.type != HAMMER2_BREF_TYPE_DATA)
			return (EIO);
		if (bref.key > off) {
			n = bref.key - off;
			memset(dst, 0, n);
			dst += n;
			off += n;
			*nread += n;
		}
		bend = h2_kend(&bref);
		if (bend >= end)
			bend = end - 1;
		n = bend - off + 1;
		skip = off - bref.key;
		if (h2_bradix(&bref) == 0) {
			memset(dst, 0, n);	/* no media data */
		} else {
			error = h2_block(v, &bref, &c);
			if (error != 0)
				return (error);
			if (skip + n > c->c_len) {
				h2_unpin(c);
				return (EIO);
			}
			memcpy(dst, c->c_buf + skip, n);
			h2_unpin(c);
		}
		dst += n;
		off += n;
		*nread += n;
	}
	return (0);
}

/*
 * Resolve path from the PFS root, following symbolic links (all of them,
 * like the other libsa file systems).
 */
static int
h2_resolve(struct h2_pfs *p, const char *path, struct h2_inode *out)
{
	struct h2_inode *dir, *ino;
	char *buf, *rest, *link;
	const char *cp;
	size_t len, n, rlen;
	int error, nlinks;

	dir = malloc(sizeof(*dir));
	ino = malloc(sizeof(*ino));
	buf = malloc(H2_MAXPATH + 1);
	link = malloc(H2_MAXPATH + 1);
	if (dir == NULL || ino == NULL || buf == NULL || link == NULL) {
		error = ENOMEM;
		goto done;
	}
	if (strlen(path) > H2_MAXPATH) {
		error = ENAMETOOLONG;
		goto done;
	}
	strcpy(buf, path);
	*dir = p->p_root;
	nlinks = 0;
	rest = buf;
	error = 0;
	for (;;) {
		while (*rest == '/')
			rest++;
		if (*rest == '\0')
			break;
		for (len = 0; rest[len] != '\0' && rest[len] != '/'; len++)
			;
		cp = rest;
		rest += len;
		if (len == 1 && cp[0] == '.')
			continue;
		if (len == 2 && cp[0] == '.' && cp[1] == '.') {
			if (dir->ip.meta.inum == p->p_root.ip.meta.inum)
				continue;
			error = h2_inum(p, dir->ip.meta.iparent, ino);
			if (error != 0)
				goto done;
			*dir = *ino;
			continue;
		}
		error = h2_dir_lookup(p, dir, cp, len, ino);
		if (error != 0)
			goto done;
		if (ino->ip.meta.type == HAMMER2_OBJTYPE_SOFTLINK) {
			if (++nlinks > H2_MAXSYMLINKS) {
				error = ELOOP;
				goto done;
			}
			if (ino->ip.meta.size > H2_MAXPATH) {
				error = ENAMETOOLONG;
				goto done;
			}
			error = h2_read(p->p_vol, ino, 0, link,
			    (size_t)ino->ip.meta.size, &n);
			if (error != 0)
				goto done;
			link[n] = '\0';
			rlen = strlen(rest);
			if (strlen(link) + rlen > H2_MAXPATH) {
				error = ENAMETOOLONG;
				goto done;
			}
			/* link target followed by what is left of path */
			memmove(buf + strlen(link), rest, rlen + 1);
			memcpy(buf, link, strlen(link));
			rest = buf;
			if (*rest == '/')
				*dir = p->p_root;
			continue;
		}
		if (*rest != '\0' &&
		    ino->ip.meta.type != HAMMER2_OBJTYPE_DIRECTORY) {
			error = ENOTDIR;
			goto done;
		}
		*dir = *ino;
	}
	*out = *dir;
done:
	free(dir);
	free(ino);
	free(buf);
	free(link);
	return (error);
}

static int
h2_pfs_open(struct h2_vol *v, const char *pfsname, struct h2_pfs *p)
{
	p->p_vol = v;
	return (h2_pfs_lookup(v, pfsname, &p->p_root));
}

static mode_t
h2_type_mode(uint8_t type)
{
	switch (type) {
	case HAMMER2_OBJTYPE_DIRECTORY:
		return (S_IFDIR);
	case HAMMER2_OBJTYPE_REGFILE:
		return (S_IFREG);
	case HAMMER2_OBJTYPE_FIFO:
		return (S_IFIFO);
	case HAMMER2_OBJTYPE_CDEV:
		return (S_IFCHR);
	case HAMMER2_OBJTYPE_BDEV:
		return (S_IFBLK);
	case HAMMER2_OBJTYPE_SOFTLINK:
		return (S_IFLNK);
	case HAMMER2_OBJTYPE_SOCKET:
		return (S_IFSOCK);
	default:
		return (0);
	}
}

static int
h2_type_dtype(uint8_t type)
{
	switch (type) {
	case HAMMER2_OBJTYPE_DIRECTORY:
		return (DT_DIR);
	case HAMMER2_OBJTYPE_REGFILE:
		return (DT_REG);
	case HAMMER2_OBJTYPE_FIFO:
		return (DT_FIFO);
	case HAMMER2_OBJTYPE_CDEV:
		return (DT_CHR);
	case HAMMER2_OBJTYPE_BDEV:
		return (DT_BLK);
	case HAMMER2_OBJTYPE_SOFTLINK:
		return (DT_LNK);
	case HAMMER2_OBJTYPE_SOCKET:
		return (DT_SOCK);
	default:
		return (DT_UNKNOWN);
	}
}

static void
h2_stat(const struct h2_inode *ino, struct stat *sb)
{
	const hammer2_inode_meta_t *m = &ino->ip.meta;

	memset(sb, 0, sizeof(*sb));
	sb->st_mode = (m->mode & 07777) | h2_type_mode(m->type);
	sb->st_uid = *(const uint32_t *)&m->uid.node[2];
	sb->st_gid = *(const uint32_t *)&m->gid.node[2];
	sb->st_size = m->size;
	sb->st_ino = m->inum;
	sb->st_nlink = m->nlinks;
	sb->st_mtime = m->mtime / 1000000;
}

/*
 * Next visible entry of directory dir with a key >= *cookie.  Advances
 * *cookie past it.  ENOENT at the end.
 */
static int
h2_readdir(struct h2_pfs *p, const struct h2_inode *dir, uint64_t *cookie,
    char *name, size_t *lenp, uint8_t *dtype, hammer2_tid_t *inum)
{
	const hammer2_blockref_t *bs;
	hammer2_blockref_t bref;
	struct h2_inode *ino;
	hammer2_key_t key;
	int error, n;

	if (dir->ip.meta.type != HAMMER2_OBJTYPE_DIRECTORY)
		return (ENOTDIR);
	bs = h2_inode_blockset(dir);
	if (bs == NULL)
		return (ENOENT);
	key = *cookie | HAMMER2_DIRHASH_VISIBLE;
	if (*cookie == HAMMER2_KEY_MAX)
		return (ENOENT);
	for (n = 0; n < 16; ++n) {
		error = h2_lookup(p->p_vol, bs, HAMMER2_SET_COUNT, key,
		    HAMMER2_KEY_MAX, &bref, 0);
		if (error != 0)
			return (error);
		if (!h2_next(&bref, &key))
			key = HAMMER2_KEY_MAX;
		*cookie = key;
		switch (bref.type) {
		case HAMMER2_BREF_TYPE_DIRENT:
			error = h2_dirent_name(p->p_vol, &bref, name, lenp);
			if (error != 0)
				return (error);
			*dtype = h2_type_dtype(bref.embed.dirent.type);
			*inum = bref.embed.dirent.inum;
			return (0);
		case HAMMER2_BREF_TYPE_INODE:
			ino = malloc(sizeof(*ino));
			if (ino == NULL)
				return (ENOMEM);
			error = h2_inode_load(p->p_vol, &bref, ino);
			if (error == 0) {
				*lenp = ino->ip.meta.name_len;
				memcpy(name, ino->ip.filename, *lenp);
				name[*lenp] = '\0';
				*dtype = h2_type_dtype(ino->ip.meta.type);
				*inum = ino->ip.meta.inum;
			}
			free(ino);
			return (error);
		}
		/* not an entry: skip it */
		if (*cookie == HAMMER2_KEY_MAX)
			return (ENOENT);
		key = *cookie;
	}
	return (EIO);
}

void
hammer2_format_fsid(const void *fsid, char *buf, size_t size)
{
	const struct uuid *u = fsid;

	snprintf(buf, size,
	    "%08x-%04x-%04x-%02x%02x-%02x%02x%02x%02x%02x%02x",
	    u->time_low, u->time_mid, u->time_hi_and_version,
	    u->clock_seq_hi_and_reserved, u->clock_seq_low, u->node[0],
	    u->node[1], u->node[2], u->node[3], u->node[4], u->node[5]);
}

#ifndef H2_HOST
#include "hammer2_sa.c"
#endif
