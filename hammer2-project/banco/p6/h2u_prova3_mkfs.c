/*
 * h2u_prova3_mkfs.c -- P6 (b) tappa 3: la creazione del volume col codice di newfs_hammer2 (mkfs_hammer2.c), come
 * newfs_hammer2 -L <label> <immagine>. File separato: usa le intestazioni userland di sbin/hammer2.   [claude 01/12/2026]
 */
#include <stdlib.h>
#include <string.h>
#include "mkfs_hammer2.h"

int prova_mkfs(const char *path, const char *label);

int
prova_mkfs(const char *path, const char *label)
{
	hammer2_mkfs_options_t opt;
	char *av[1];

	hammer2_mkfs_init(&opt);
	opt.Label[opt.NLabels++] = strdup(label);
	av[0] = strdup(path);
	hammer2_mkfs(1, av, &opt);
	hammer2_mkfs_cleanup(&opt);
	free(av[0]);
	return (0);
}
