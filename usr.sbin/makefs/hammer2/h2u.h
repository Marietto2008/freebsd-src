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
 * h2u.h: the interfaces between the parts of h2u and makefs, which are not
 * the kernel's.
 */

#ifndef _H2U_H_
#define	_H2U_H_

/* h2u_vfs.c */
void	h2u_vfs_init(void);
struct vnode *h2u_dev_create(const char *, int, off_t, u_int);
int	h2u_mount(struct vfsops *, const char *, const char *, const char *,
	    uint64_t, struct mount **);
int	h2u_unmount(struct mount *, int);
int	h2u_vnlru(struct mount *, int);
void	h2u_set_timestamp(const struct timespec *);
/* the branch of _vn_lock() (copied) for VI_DELAYED_SETSIZE */
int	vn_lock_delayed_setsize(struct vnode *, int, const char *, int);
/* defined in the generated vnode_if.c, called by a SYSINIT in the kernel */
void	vfs_vector_op_register(struct vop_vector *);

/* h2u_buf.c */
extern struct buf_ops buf_ops_bio;
extern long h2u_maxlruspace;
b_strategy_t	h2u_g_vfs_strategy;
struct g_provider *h2u_g_provider(const char *, int, off_t, u_int);
int	h2u_vinvalbuf(struct vnode *, int);
void	h2u_buf_stats(long *, long *);

#endif /* !_H2U_H_ */
