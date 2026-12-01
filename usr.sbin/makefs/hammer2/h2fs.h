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
 * h2fs.h: the interface between makefs' hammer2.c and h2u_fs.c, which runs
 * the kernel's hammer2 through h2u.  Only types both sides know: the two
 * are compiled with different headers (userland, and the kernel's view).
 * A node is a referenced, unlocked vnode, opaque to makefs.
 */

#ifndef _H2FS_H_
#define	_H2FS_H_

struct stat;
typedef struct h2fs_node h2fs_node;

int	h2fs_mount(const char *image, int fd, off_t size, const char *label,
	    const struct timespec *now);
int	h2fs_root(h2fs_node **);
int	h2fs_setalgo(h2fs_node *, int comp, int check);
int	h2fs_mkdir(h2fs_node *dir, const char *name, const struct stat *,
	    h2fs_node **);
int	h2fs_create(h2fs_node *dir, const char *name, const struct stat *,
	    const char *contents, h2fs_node **);
int	h2fs_symlink(h2fs_node *dir, const char *name, const struct stat *,
	    const char *target, h2fs_node **);
int	h2fs_mknod(h2fs_node *dir, const char *name, const struct stat *,
	    h2fs_node **);
int	h2fs_link(h2fs_node *dir, const char *name, h2fs_node *);
int	h2fs_setattr(h2fs_node *, const struct stat *);
void	h2fs_release(h2fs_node *);
int	h2fs_sync(int force);
int	h2fs_unmount(void);

#endif /* !_H2FS_H_ */
