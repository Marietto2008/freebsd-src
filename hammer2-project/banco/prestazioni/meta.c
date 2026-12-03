/*
 * meta.c -- confronto HAMMER2/UFS/ZFS, prova P7: metadati.  Ogni fase stampa "<fase> <secondi> <operazioni/s>".
 *
 *   meta crea <dir> <ndirs> <files per dir> <bytes>	mkdir + open/write/close di ogni file, poi sync()
 *   meta stat <dir>					stat() di ogni file
 *   meta elenca <dir>					opendir/readdir di ogni cartella
 *   meta leggi <dir>					open/read/close di ogni file
 *   meta cancella <dir>					unlink di ogni file e rmdir delle cartelle, poi sync()
 *
 * Il numero di cartelle e di file e' scritto in <dir>/.meta da "crea".   [claude 03/12/2026]
 */
#include <sys/types.h>
#include <sys/stat.h>
#include <dirent.h>
#include <err.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static double
now(void)
{
	struct timespec t;

	clock_gettime(CLOCK_MONOTONIC, &t);
	return (t.tv_sec + t.tv_nsec / 1e9);
}

static void
leggi_dim(const char *dir, int *nd, int *nf)
{
	char p[1024];
	FILE *f;

	snprintf(p, sizeof(p), "%s/.meta", dir);
	if ((f = fopen(p, "r")) == NULL || fscanf(f, "%d %d", nd, nf) != 2)
		errx(1, "%s: run crea first", p);
	fclose(f);
}

int
main(int argc, char **argv)
{
	static char buf[1 << 20];
	char p[1024];
	struct stat sb;
	struct dirent *de;
	DIR *d;
	int nd, nf, sz, i, j, fd;
	long n = 0;
	double t0, t;

	if (argc < 3)
		errx(2, "meta crea|stat|elenca|leggi|cancella <dir> ...");
	t0 = now();
	if (strcmp(argv[1], "crea") == 0) {
		if (argc != 6)
			errx(2, "meta crea <dir> <ndirs> <files> <bytes>");
		nd = atoi(argv[3]); nf = atoi(argv[4]); sz = atoi(argv[5]);
		if (sz < 0 || (size_t)sz > sizeof(buf))
			errx(2, "bytes 0..%zu", sizeof(buf));
		arc4random_buf(buf, sz);	/* incomprimibile */
		for (i = 0; i < nd; i++) {
			snprintf(p, sizeof(p), "%s/d%04d", argv[2], i);
			if (mkdir(p, 0755) != 0)
				err(1, "%s", p);
			for (j = 0; j < nf; j++) {
				snprintf(p, sizeof(p), "%s/d%04d/f%04d", argv[2], i, j);
				if ((fd = open(p, O_WRONLY | O_CREAT | O_EXCL, 0644)) < 0 ||
				    write(fd, buf, sz) != sz || close(fd) != 0)
					err(1, "%s", p);
				n++;
			}
		}
		sync();
		snprintf(p, sizeof(p), "%s/.meta", argv[2]);
		if ((fd = open(p, O_WRONLY | O_CREAT | O_TRUNC, 0644)) < 0 || dprintf(fd, "%d %d\n", nd, nf) < 0 ||
		    close(fd) != 0)
			err(1, "%s", p);
	} else {
		leggi_dim(argv[2], &nd, &nf);
		for (i = 0; i < nd; i++) {
			if (strcmp(argv[1], "elenca") == 0) {
				snprintf(p, sizeof(p), "%s/d%04d", argv[2], i);
				if ((d = opendir(p)) == NULL)
					err(1, "%s", p);
				while ((de = readdir(d)) != NULL)
					n++;
				closedir(d);
				continue;
			}
			for (j = 0; j < nf; j++) {
				snprintf(p, sizeof(p), "%s/d%04d/f%04d", argv[2], i, j);
				if (strcmp(argv[1], "stat") == 0) {
					if (stat(p, &sb) != 0)
						err(1, "%s", p);
				} else if (strcmp(argv[1], "leggi") == 0) {
					if ((fd = open(p, O_RDONLY)) < 0 || read(fd, buf, sizeof(buf)) < 0 || close(fd) != 0)
						err(1, "%s", p);
				} else if (strcmp(argv[1], "cancella") == 0) {
					if (unlink(p) != 0)
						err(1, "%s", p);
				} else
					errx(2, "fase sconosciuta: %s", argv[1]);
				n++;
			}
			if (strcmp(argv[1], "cancella") == 0) {
				snprintf(p, sizeof(p), "%s/d%04d", argv[2], i);
				if (rmdir(p) != 0)
					err(1, "%s", p);
			}
		}
		if (strcmp(argv[1], "cancella") == 0)
			sync();
	}
	t = now() - t0;
	printf("%s %.2f %.0f\n", argv[1], t, n / t);
	return (0);
}
