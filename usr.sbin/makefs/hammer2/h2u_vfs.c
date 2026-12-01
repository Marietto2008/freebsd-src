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
 * h2u_vfs.c: the VFS around sys/fs/hammer2 for makefs: the default vnode
 * operations, vnodes, the mount, the vnode hash and namei(9).
 */

#include <sys/param.h>
#include <sys/systm.h>
#include <sys/linker_set.h>
#include <sys/vnode.h>

#include "h2u.h"

/* As sys/kern/vfs_default.c. */
int
vop_panic(struct vop_generic_args *ap)
{

	panic("filesystem goof: vop_panic[%s]", ap->a_desc->vdesc_name);
}

static int
h2u_vop_eopnotsupp(struct vop_generic_args *ap __unused)
{

	return (EOPNOTSUPP);
}

/* The operations a vnode inherits when its file system does not have them. */
struct vop_vector default_vnodeops = {
	.vop_default =		NULL,
	.vop_bypass =		h2u_vop_eopnotsupp,
};
VFS_VOP_VECTOR_REGISTER(default_vnodeops);

/* FIFOs are created by makefs, never opened. */
struct vop_vector fifo_specops = {
	.vop_default =		&default_vnodeops,
};
VFS_VOP_VECTOR_REGISTER(fifo_specops);

/*
 * As sys/kern/vfs_cache.c: the lockless lookup needs both of its operations
 * or none; without them the vector gets operations that must not be called.
 */
static int
h2u_vop_bad_vexec(struct vop_fplookup_vexec_args *ap)
{

	panic("%s: called on vnode %p", __func__, ap->a_vp);
}

static int
h2u_vop_bad_symlink(struct vop_fplookup_symlink_args *ap)
{

	panic("%s: called on vnode %p", __func__, ap->a_vp);
}

void
cache_vop_vector_register(struct vop_vector *v)
{

	if (v->vop_fplookup_vexec != NULL && v->vop_fplookup_symlink != NULL)
		return;
	if (v->vop_fplookup_vexec == NULL && v->vop_fplookup_symlink == NULL) {
		v->vop_fplookup_vexec = h2u_vop_bad_vexec;
		v->vop_fplookup_symlink = h2u_vop_bad_symlink;
		return;
	}
	panic("%s: invalid vop vector %p -- either all or none fplookup vops "
	    "need to be provided", __func__, v);
}

/*
 * The SYSINITs h2u stands in for: register every vop_vector, the
 * defaults first, as the kernel resolves the inherited operations of a
 * vector through the vectors it inherits from.
 */
SET_DECLARE(h2u_vop_vectors, struct vop_vector);

void
h2u_vfs_init(void)
{
	struct vop_vector **vpp;

	vfs_vector_op_register(&default_vnodeops);
	SET_FOREACH(vpp, h2u_vop_vectors)
		if (*vpp != &default_vnodeops)
			vfs_vector_op_register(*vpp);
}
