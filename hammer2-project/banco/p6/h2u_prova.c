/*
 * h2u_prova.c -- P6 (b) tappa 2: il primo programma collegato con hammer2 in userland. Registra i vettori VOP come
 * fanno le SYSINIT, poi chiama vfs_init e vfs_uninit di hammer2 (zone uma, lock, contatori).   [claude 01/12/2026]
 */
#include <sys/param.h>
#include <sys/mount.h>
#include <stdio.h>

void	h2u_vfs_init(void);
extern struct vfsops *h2u_vfsops_hammer2;
extern void *hammer2_zone_inode, *hammer2_zone_xops, *hammer2_zone_rbuf, *hammer2_zone_wbuf;

int
main(void)
{
	struct vfsconf vfc = { .vfc_name = "hammer2" };
	int error;

	h2u_vfs_init();
	error = h2u_vfsops_hammer2->vfs_init(&vfc);
	printf("vfs_init: %d, zone: %p %p %p %p\n", error, hammer2_zone_inode, hammer2_zone_xops,
	    hammer2_zone_rbuf, hammer2_zone_wbuf);
	error = h2u_vfsops_hammer2->vfs_uninit(&vfc);
	printf("vfs_uninit: %d, zone: %p %p %p %p\n", error, hammer2_zone_inode, hammer2_zone_xops,
	    hammer2_zone_rbuf, hammer2_zone_wbuf);
	return (0);
}
