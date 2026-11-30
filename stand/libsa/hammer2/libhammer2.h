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

#ifndef _LIBHAMMER2_H_
#define	_LIBHAMMER2_H_

/* Read len bytes at byte offset off of the volume; 0 or an errno. */
typedef int h2_read_t(void *arg, uint64_t off, void *buf, size_t len);

#define	HAMMER2_PFSNAMELEN	256	/* HAMMER2_INODE_MAXNAME */

void	hammer2_format_fsid(const void *fsid, char *buf, size_t size);

#ifndef H2_HOST
/*
 * hammer2:<disk>@<pfs>:  -- for example hammer2:disk0p2@ROOT:
 */
struct hammer2_devdesc {
	struct devdesc	dd;
	char		d_disk[DEV_DEVLEN];	/* disk device, without ':' */
	char		d_pfs[HAMMER2_PFSNAMELEN + 1];
};

extern struct devsw hammer2_dev;
extern struct fs_ops hammer2_fsops;

/* Register the HAMMER2 volume on a disk device ("disk0p2:"), if any. */
int	hammer2_probe_dev(const char *devname);

/*
 * The PFS to boot from the volume on disk (D9): hammer2_be if set and
 * present, else ROOT.  ENOENT, after listing the PFSes, if neither exists.
 */
int	hammer2_boot_pfs(const char *disk, char *pfs, size_t size);

/*
 * vfs.root.mountfrom for a hammer2: currdev (D8):
 * hammer2:/dev/hammer2id/<fsid>@<pfs>
 */
int	hammer2_currdev_rootspec(const char *currdev, char *buf, size_t size);
#endif

#endif /* !_LIBHAMMER2_H_ */
