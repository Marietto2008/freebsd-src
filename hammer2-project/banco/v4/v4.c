/*
 * v4.c -- V4 (brief §6): consistency of HAMMER2 snapshots of a busy, live root.
 *
 *   v4 carico <dir> <logdir> <workers> <seconds>
 *	Each worker owns <dir>/w<N>/f00..f15.  Every block is 64 KiB (the HAMMER2 logical block) and carries a
 *	header (worker, file, block, generation) and a payload derived from it, so any block read back can be checked
 *	on its own.  Operations, chosen at random: overwrite one block in place (one pwrite), append one block,
 *	replace the whole file (write a .tmp copy, rename over), and sometimes fsync.  Files only grow.  Every
 *	operation is logged with its start and end time (CLOCK_MONOTONIC) in <logdir>/w<N>.log (binary).
 *   v4 ora
 *	Prints CLOCK_MONOTONIC in ns (to bracket a snapshot: t0 before, t1 after).
 *   v4 verifica <dir> <logdir> <t0> <t1>
 *	Checks a snapshot of <dir> taken between t0 and t1: every block is intact (header and payload), every file
 *	is a whole number of blocks, and each block's generation lies between the newest operation on it that ended
 *	before t0 (it must be there) and the operations that started before t1 (nothing from the future).
 *	A block that does not exist must not have been written by an operation that ended before t0.
 *	Exit 0 = consistent; the last line says how many blocks and files were checked.
 *	With t0 "-": integrity only (header, payload, whole blocks), for snapshots the logs do not fully cover.
 *
 * [claude 03/12/2026]
 */
#include <sys/types.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <err.h>
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#define	BLK	65536
#define	NFILES	16
#define	MAXBLK	64
#define	MAXW	64
#define	MAGIC	0x48325634424c4b31ULL	/* "H2V4BLK1" */

enum { OP_WRITE = 1, OP_APPEND = 2, OP_REPLACE = 3 };

struct hdr {
	uint64_t magic;
	uint32_t w, f, b, pad;
	uint64_t gen;
};

struct rec {			/* one logged operation: blocks [b0, b0 + nb) of file f got generation gen */
	uint32_t op, f, b0, nb;
	uint64_t gen;
	int64_t ts, te;
};

static int64_t
now(void)
{
	struct timespec t;

	clock_gettime(CLOCK_MONOTONIC, &t);
	return ((int64_t)t.tv_sec * 1000000000 + t.tv_nsec);
}

static void
fill(unsigned char *p, uint32_t w, uint32_t f, uint32_t b, uint64_t gen)
{
	struct hdr h = { MAGIC, w, f, b, 0, gen };
	uint64_t x = (gen * 0x9e3779b97f4a7c15ULL) ^ ((uint64_t)w << 48) ^ ((uint64_t)f << 32) ^ b ^ 1;
	size_t i;

	memcpy(p, &h, sizeof(h));
	for (i = sizeof(h); i + 8 <= BLK; i += 8) {
		x ^= x << 13; x ^= x >> 7; x ^= x << 17;
		memcpy(p + i, &x, 8);
	}
}

/* 0 = intact; sets *gen.  1 = bad header, 2 = bad payload */
static int
check(const unsigned char *p, uint32_t w, uint32_t f, uint32_t b, uint64_t *gen)
{
	static unsigned char q[BLK];
	struct hdr h;

	memcpy(&h, p, sizeof(h));
	if (h.magic != MAGIC || h.w != w || h.f != f || h.b != b)
		return (1);
	fill(q, w, f, b, h.gen);
	if (memcmp(p, q, BLK) != 0)
		return (2);
	*gen = h.gen;
	return (0);
}

static volatile sig_atomic_t stop;
static void onsig(int s) { (void)s; stop = 1; }

static void
worker(const char *dir, const char *logdir, uint32_t w, int secs)
{
	char path[1024], tmp[1024];
	static unsigned char buf[BLK];
	uint32_t nb[NFILES];
	uint64_t gen = 0;
	FILE *log;
	int64_t end = now() + (int64_t)secs * 1000000000;
	struct rec r;
	uint32_t f, b, i;
	int fd;

	srandom(w * 7919 + 17);
	snprintf(path, sizeof(path), "%s/w%u", dir, w);
	if (mkdir(path, 0755) != 0 && errno != EEXIST)
		err(1, "mkdir %s", path);
	snprintf(path, sizeof(path), "%s/w%u.log", logdir, w);
	if ((log = fopen(path, "w")) == NULL)
		err(1, "%s", path);
	setvbuf(log, NULL, _IONBF, 0);	/* one write(2) per record: a panic loses at most the last one */
	memset(nb, 0, sizeof(nb));
	while (!stop && now() < end) {
		f = random() % NFILES;
		snprintf(path, sizeof(path), "%s/w%u/f%02u", dir, w, f);
		r.f = f;
		r.gen = ++gen;
		r.ts = now();
		i = random() % 10;
		if (nb[f] == 0 || (i < 2 && nb[f] < MAXBLK)) {		/* append */
			b = nb[f];
			if ((fd = open(path, O_WRONLY | O_CREAT, 0644)) < 0)
				err(1, "%s", path);
			fill(buf, w, f, b, gen);
			if (pwrite(fd, buf, BLK, (off_t)b * BLK) != BLK)
				err(1, "pwrite %s", path);
			r.op = OP_APPEND; r.b0 = b; r.nb = 1;
			nb[f]++;
		} else if (i < 8) {					/* overwrite one block */
			b = random() % nb[f];
			if ((fd = open(path, O_WRONLY)) < 0)
				err(1, "%s", path);
			fill(buf, w, f, b, gen);
			if (pwrite(fd, buf, BLK, (off_t)b * BLK) != BLK)
				err(1, "pwrite %s", path);
			r.op = OP_WRITE; r.b0 = b; r.nb = 1;
		} else {						/* replace through rename */
			snprintf(tmp, sizeof(tmp), "%s.tmp", path);
			if ((fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC, 0644)) < 0)
				err(1, "%s", tmp);
			for (b = 0; b < nb[f]; b++) {
				fill(buf, w, f, b, gen);
				if (pwrite(fd, buf, BLK, (off_t)b * BLK) != BLK)
					err(1, "pwrite %s", tmp);
			}
			if (random() % 2 == 0 && fsync(fd) != 0)
				err(1, "fsync %s", tmp);
			close(fd);
			if (rename(tmp, path) != 0)
				err(1, "rename %s", tmp);
			r.op = OP_REPLACE; r.b0 = 0; r.nb = nb[f];
			fd = -1;
		}
		if (fd >= 0) {
			if (random() % 4 == 0 && fsync(fd) != 0)
				err(1, "fsync %s", path);
			close(fd);
		}
		r.te = now();
		if (fwrite(&r, sizeof(r), 1, log) != 1)
			err(1, "log");
	}
	if (fclose(log) != 0)
		err(1, "log");
	exit(0);
}

static int
carico(int argc, char **argv)
{
	int nw, secs, i, st, bad = 0;
	pid_t p;

	if (argc != 6)
		errx(2, "v4 carico <dir> <logdir> <workers> <seconds>");
	nw = atoi(argv[4]);
	secs = atoi(argv[5]);
	if (nw < 1 || nw > MAXW)
		errx(2, "workers 1..%d", MAXW);
	signal(SIGTERM, onsig);
	signal(SIGINT, onsig);
	for (i = 0; i < nw; i++) {
		if ((p = fork()) < 0)
			err(1, "fork");
		if (p == 0)
			worker(argv[2], argv[3], i, secs);
	}
	while (wait(&st) > 0)
		if (!WIFEXITED(st) || WEXITSTATUS(st) != 0)
			bad++;
	printf("carico finito: %d worker, %d falliti\n", nw, bad);
	return (bad != 0);
}

struct blkinfo {
	uint64_t must;		/* newest generation of an operation that ended before t0 (0 = none) */
	uint64_t *ok;		/* generations allowed (started before t1, newer than must) */
	size_t nok, aok;
};

static int
verifica(int argc, char **argv)
{
	static struct blkinfo bi[MAXW][NFILES][MAXBLK];
	static unsigned char buf[BLK];
	char path[1024];
	struct rec r;
	struct stat sb;
	int64_t t0, t1;
	uint32_t w, f, b, nw = 0;
	uint64_t g, nblk = 0, nfile = 0, nerr = 0;
	size_t k;
	FILE *log;
	int fd, rc, found, solo;

	if (argc != 6)
		errx(2, "v4 verifica <dir> <logdir> <t0> <t1>");
	solo = strcmp(argv[4], "-") == 0;	/* t0 "-": integrity only (header, payload, size), no log window */
	t0 = strtoll(argv[4], NULL, 10);
	t1 = strtoll(argv[5], NULL, 10);
	for (w = 0; w < MAXW; w++) {
		snprintf(path, sizeof(path), "%s/w%u.log", argv[3], w);
		if ((log = fopen(path, "r")) == NULL)
			break;
		nw = w + 1;
		while (fread(&r, sizeof(r), 1, log) == 1) {
			for (b = r.b0; b < r.b0 + r.nb; b++) {
				struct blkinfo *p = &bi[w][r.f][b];

				if (r.te < t0) {
					if (r.gen > p->must)
						p->must = r.gen;
				} else if (r.ts < t1) {
					if (p->nok == p->aok) {
						p->aok = p->aok ? p->aok * 2 : 8;
						p->ok = realloc(p->ok, p->aok * sizeof(*p->ok));
						if (p->ok == NULL)
							err(1, "realloc");
					}
					p->ok[p->nok++] = r.gen;
				}
			}
		}
		fclose(log);
	}
	if (nw == 0)
		errx(1, "no logs in %s", argv[3]);
	for (w = 0; w < nw; w++) {
		for (f = 0; f < NFILES; f++) {
			snprintf(path, sizeof(path), "%s/w%u/f%02u", argv[2], w, f);
			fd = open(path, O_RDONLY);
			if (fd < 0) {
				sb.st_size = 0;
			} else {
				if (fstat(fd, &sb) != 0)
					err(1, "%s", path);
				nfile++;
				if (sb.st_size % BLK != 0) {
					printf("ERRORE %s: size %jd is not a whole number of blocks\n", path,
					    (intmax_t)sb.st_size);
					nerr++;
				}
			}
			for (b = 0; b < MAXBLK; b++) {
				struct blkinfo *p = &bi[w][f][b];

				if ((off_t)(b + 1) * BLK > sb.st_size) {
					if (!solo && p->must != 0) {
						printf("ERRORE %s block %u: missing, but gen %ju ended before t0\n",
						    path, b, (uintmax_t)p->must);
						nerr++;
					}
					continue;
				}
				if (pread(fd, buf, BLK, (off_t)b * BLK) != BLK)
					err(1, "pread %s", path);
				nblk++;
				rc = check(buf, w, f, b, &g);
				if (rc != 0) {
					printf("ERRORE %s block %u: %s\n", path, b,
					    rc == 1 ? "bad header" : "bad payload");
					nerr++;
					continue;
				}
				found = solo || (g == p->must);
				for (k = 0; !found && k < p->nok; k++)
					found = (p->ok[k] == g && g > p->must);
				if (!found) {
					printf("ERRORE %s block %u: gen %ju outside [must %ju, started before t1]\n",
					    path, b, (uintmax_t)g, (uintmax_t)p->must);
					nerr++;
				}
			}
			if (fd >= 0)
				close(fd);
		}
	}
	printf("verifica %s: %u worker, %ju file, %ju blocchi, %ju errori\n", argv[2], nw,
	    (uintmax_t)nfile, (uintmax_t)nblk, (uintmax_t)nerr);
	return (nerr != 0);
}

int
main(int argc, char **argv)
{
	if (argc >= 2 && strcmp(argv[1], "carico") == 0)
		return (carico(argc, argv));
	if (argc >= 2 && strcmp(argv[1], "verifica") == 0)
		return (verifica(argc, argv));
	if (argc == 2 && strcmp(argv[1], "ora") == 0) {
		printf("%jd\n", (intmax_t)now());
		return (0);
	}
	errx(2, "v4 carico|verifica|ora ...");
}
