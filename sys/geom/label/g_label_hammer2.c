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
 * HAMMER2 file system IDs: /dev/hammer2id/<fsid> for a single-volume HAMMER2
 * file system, so that the loader and the kernel can name the root volume
 * without agreeing on disk numbering (the same idea as ufsid).
 *
 * Only the on-disk format header is used, not the hammer2 module, so the
 * label works whether or not HAMMER2 is in the kernel.  The volume header is
 * accepted only if its magic and its three CRCs match.  HAMMER2's CRC is the
 * iSCSI CRC32C, iscsi_crc32(b, n) == ~calculate_crc32c(~0, b, n); this was
 * checked bit for bit against the vendor code (standard vector, 200000 random
 * buffers, real volume headers, table and SSE4.2 paths).
 */

#include <sys/param.h>
#include <sys/systm.h>
#include <sys/gsb_crc32.h>
#include <sys/malloc.h>
#include <sys/uuid.h>

#include <fs/hammer2/hammer2_disk.h>

#include <geom/geom.h>
#include <geom/geom_dbg.h>
#include <geom/label/g_label.h>

static uint32_t
g_label_hammer2_crc(const void *buf, size_t size)
{

	return (~calculate_crc32c(~0U, buf, size));
}

/* A volume header with the right magic and three matching CRCs. */
static bool
g_label_hammer2_valid(const hammer2_volume_data_t *vd)
{
	const uint8_t *p = (const uint8_t *)vd;

	if (vd->magic != HAMMER2_VOLUME_ID_HBO)
		return (false);
	if (vd->icrc_sects[HAMMER2_VOL_ICRC_SECT0] !=
	    g_label_hammer2_crc(p + HAMMER2_VOLUME_ICRC0_OFF,
	    HAMMER2_VOLUME_ICRC0_SIZE))
		return (false);
	if (vd->icrc_sects[HAMMER2_VOL_ICRC_SECT1] !=
	    g_label_hammer2_crc(p + HAMMER2_VOLUME_ICRC1_OFF,
	    HAMMER2_VOLUME_ICRC1_SIZE))
		return (false);
	if (vd->icrc_volheader !=
	    g_label_hammer2_crc(p + HAMMER2_VOLUME_ICRCVH_OFF,
	    HAMMER2_VOLUME_ICRCVH_SIZE))
		return (false);
	return (true);
}

static void
g_label_hammer2_taste(struct g_consumer *cp, char *label, size_t size)
{
	struct g_provider *pp;
	hammer2_volume_data_t *vd, *best;
	struct uuid fstype;
	off_t off;
	int i;

	g_topology_assert_not();
	pp = cp->provider;
	label[0] = '\0';
	best = NULL;

	KASSERT(pp->sectorsize != 0, ("Tasting a disk with 0 sectorsize"));
	if (HAMMER2_VOLUME_BYTES % pp->sectorsize != 0)
		return;
	if (parse_uuid(HAMMER2_UUID_STRING, &fstype) != 0)
		return;

	/*
	 * Up to HAMMER2_NUM_VOLHDRS copies of the volume header, one at the
	 * start of each 2GB zone; the kernel mounts the valid one with the
	 * highest mirror_tid, and so does this.
	 */
	for (i = 0; i < HAMMER2_NUM_VOLHDRS; i++) {
		off = (off_t)i * HAMMER2_ZONE_BYTES64;
		if (off + HAMMER2_VOLUME_BYTES > pp->mediasize)
			break;
		vd = g_read_data(cp, off, HAMMER2_VOLUME_BYTES, NULL);
		if (vd == NULL)
			continue;
		if (!g_label_hammer2_valid(vd) ||
		    (best != NULL && vd->mirror_tid <= best->mirror_tid)) {
			g_free(vd);
			continue;
		}
		if (best != NULL)
			g_free(best);
		best = vd;
	}
	if (best == NULL)
		return;

	/*
	 * Root volume of a HAMMER2 file system made of this volume alone:
	 * nvolumes is 0 in version 1 headers and 1 from version 2 on.
	 */
	if (best->volu_id != HAMMER2_ROOT_VOLUME ||
	    memcmp(&best->fstype, &fstype, sizeof(fstype)) != 0)
		goto out;
	if (best->version >= HAMMER2_VOL_VERSION_MULTI_VOLUMES ?
	    best->nvolumes != 1 : best->nvolumes != 0)
		goto out;

	G_LABEL_DEBUG(1, "HAMMER2 file system detected on %s.", pp->name);
	snprintf_uuid(label, size, &best->fsid);
out:
	g_free(best);
}

struct g_label_desc g_label_hammer2 = {
	.ld_taste = g_label_hammer2_taste,
	.ld_dirprefix = "hammer2id/",
	.ld_enabled = 1
};

G_LABEL_INIT(hammer2id, g_label_hammer2,
    "Create device nodes for HAMMER2 file system IDs");
