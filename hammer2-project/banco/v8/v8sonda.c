/*
 * v8sonda.c -- V8 (brief §6): what a user notices while bulkfree runs.  Every <ms> milliseconds, for <s> seconds,
 * one interactive-sized operation, timed with CLOCK_MONOTONIC:
 *   stat	stat() of a random file of a tree prepared with `v8sonda prepara`
 *   leggi	open + read 16 KiB + close of a random file of that tree (cold after `prepara`: the tree is large)
 *   crea	create + write 4 KiB + fsync + close of a new file (removed by truncation of a single file: no unlink)
 *   ls	opendir + readdir of a random directory of the tree
 * Output: one line per operation "<t_ns> <kind> <latency_us>"; a summary (p50, p99, max per kind) on stderr.
 *
 *   v8sonda prepara <dir> <ndirs> <files per dir>
 *   v8sonda misura <dir> <ms> <s> > lat.txt
 * [claude 03/12/2026]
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
#include <signal.h>
#include <unistd.h>

static volatile sig_atomic_t stop;	/* SIGINT/SIGTERM: stop and print the summary */
static void onsig(int s) { (void)s; stop = 1; }

static int64_t
now(void)
{
	struct timespec t;

	clock_gettime(CLOCK_MONOTONIC, &t);
	return ((int64_t)t.tv_sec * 1000000000 + t.tv_nsec);
}

static int
cmp(const void *a, const void *b)
{
	int64_t x = *(const int64_t *)a, y = *(const int64_t *)b;

	return (x < y ? -1 : x > y);
}

#define	K	4
static const char *kind[K] = { "stat", "leggi", "crea", "ls" };

int
main(int argc, char **argv)
{
	char p[1024], buf[16384];
	int nd, nf, i, j, k, fd, ms, secs;
	int64_t t, t0, end, *lat[K];
	size_t n[K], cap;
	struct stat sb;
	DIR *d;

	if (argc == 5 && strcmp(argv[1], "prepara") == 0) {
		nd = atoi(argv[3]); nf = atoi(argv[4]);
		memset(buf, 'x', sizeof(buf));
		for (i = 0; i < nd; i++) {
			snprintf(p, sizeof(p), "%s/d%04d", argv[2], i);
			if (mkdir(p, 0755) != 0)
				err(1, "%s", p);
			for (j = 0; j < nf; j++) {
				snprintf(p, sizeof(p), "%s/d%04d/f%04d", argv[2], i, j);
				if ((fd = open(p, O_WRONLY | O_CREAT | O_EXCL, 0644)) < 0 ||
				    write(fd, buf, sizeof(buf)) != (ssize_t)sizeof(buf) || close(fd) != 0)
					err(1, "%s", p);
			}
		}
		snprintf(p, sizeof(p), "%s/dimensioni", argv[2]);
		if ((fd = open(p, O_WRONLY | O_CREAT | O_TRUNC, 0644)) < 0 ||
		    dprintf(fd, "%d %d\n", nd, nf) < 0 || close(fd) != 0)
			err(1, "%s", p);
		return (0);
	}
	if (argc != 5 || strcmp(argv[1], "misura") != 0)
		errx(2, "v8sonda prepara <dir> <ndirs> <files> | misura <dir> <ms> <s>");
	snprintf(p, sizeof(p), "%s/dimensioni", argv[2]);
	{
		FILE *f = fopen(p, "r");

		if (f == NULL || fscanf(f, "%d %d", &nd, &nf) != 2)
			errx(1, "%s: run prepara first", p);
		fclose(f);
	}
	ms = atoi(argv[3]); secs = atoi(argv[4]);
	cap = (size_t)secs * 1000 / ms + 16;
	for (k = 0; k < K; k++) {
		lat[k] = calloc(cap, sizeof(int64_t));
		n[k] = 0;
	}
	srandom((unsigned)now());
	memset(buf, 'y', 4096);
	end = now() + (int64_t)secs * 1000000000;
	signal(SIGINT, onsig);
	signal(SIGTERM, onsig);
	for (i = 0; !stop && (t0 = now()) < end; i++) {
		k = i % K;
		int a = random() % nd, b = random() % nf;
		switch (k) {
		case 0:
			snprintf(p, sizeof(p), "%s/d%04d/f%04d", argv[2], a, b);
			t = now();
			if (stat(p, &sb) != 0)
				err(1, "%s", p);
			break;
		case 1:
			snprintf(p, sizeof(p), "%s/d%04d/f%04d", argv[2], a, b);
			t = now();
			if ((fd = open(p, O_RDONLY)) < 0 || read(fd, buf + 4096, 16384 - 4096) < 0 || close(fd) != 0)
				err(1, "%s", p);
			break;
		case 2:
			snprintf(p, sizeof(p), "%s/sonda-%d", argv[2], i % 64);
			t = now();
			if ((fd = open(p, O_WRONLY | O_CREAT | O_TRUNC, 0644)) < 0 || write(fd, buf, 4096) != 4096 ||
			    fsync(fd) != 0 || close(fd) != 0)
				err(1, "%s", p);
			break;
		default:
			snprintf(p, sizeof(p), "%s/d%04d", argv[2], a);
			t = now();
			if ((d = opendir(p)) == NULL)
				err(1, "%s", p);
			while (readdir(d) != NULL)
				;
			closedir(d);
			break;
		}
		t = now() - t;
		if (n[k] < cap)
			lat[k][n[k]++] = t;
		printf("%jd %s %jd\n", (intmax_t)t0, kind[k], (intmax_t)(t / 1000));
		while (now() < t0 + (int64_t)ms * 1000000)
			usleep(1000);
	}
	fflush(stdout);
	for (k = 0; k < K; k++) {
		if (n[k] == 0)
			continue;
		qsort(lat[k], n[k], sizeof(int64_t), cmp);
		fprintf(stderr, "%-5s n=%zu p50=%.2f ms p99=%.2f ms max=%.2f ms\n", kind[k], n[k],
		    lat[k][n[k] / 2] / 1e6, lat[k][n[k] * 99 / 100] / 1e6, lat[k][n[k] - 1] / 1e6);
	}
	return (0);
}
