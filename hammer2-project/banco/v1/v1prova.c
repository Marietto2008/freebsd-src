/*
 * v1prova.c -- V1 (brief §6): the two KPI changes between stable/14 and main that the HAMMER2 port did not follow.
 *
 *   v1prova exchange <dir>	renameat2(AT_RENAME_EXCHANGE) must fail with EOPNOTSUPP and leave both files intact
 *				(the port ignored the flag and did a plain rename: the target was replaced)
 *   v1prova noreplace <dir> [n]	renameat2(AT_RENAME_NOREPLACE) racing with a create of the target, n rounds:
 *				the created file must never be replaced (kern_renameat() checks before VOP_RENAME,
 *				HAMMER2 drops and retakes the locks in between)
 *   v1prova readdir <dir>	getdirentries() with a buffer too small for one entry must fail with EINVAL, not
 *				return 0 without the eof flag (an INVARIANTS kernel panics on that: VOP_READDIR
 *				post-assertion "eofflag not set")
 * Exit 0 = the expected behaviour.  [claude 03/12/2026]
 */
#include <sys/types.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <dirent.h>
#include <err.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static void
put(const char *p, const char *s)
{
	int fd = open(p, O_WRONLY | O_CREAT | O_TRUNC, 0644);

	if (fd < 0 || write(fd, s, strlen(s)) != (ssize_t)strlen(s) || close(fd) != 0)
		err(1, "%s", p);
}

static int
get(const char *p, char *s, size_t n)
{
	int fd = open(p, O_RDONLY);
	ssize_t r;

	if (fd < 0)
		return (-1);
	r = read(fd, s, n - 1);
	close(fd);
	s[r < 0 ? 0 : r] = '\0';
	return (0);
}

static int
exchange(const char *dir)
{
	char a[1024], b[1024], s[64];
	int r, e, ok = 1;

	snprintf(a, sizeof(a), "%s/v1-a", dir);
	snprintf(b, sizeof(b), "%s/v1-b", dir);
	put(a, "AAAA");
	put(b, "BBBB");
	r = renameat2(AT_FDCWD, a, AT_FDCWD, b, AT_RENAME_EXCHANGE);
	e = errno;
	printf("renameat2(EXCHANGE) = %d (%s)\n", r, r == 0 ? "ok" : strerror(e));
	if (get(a, s, sizeof(s)) != 0 || strcmp(s, "AAAA") != 0) {
		printf("v1-a: %s\n", get(a, s, sizeof(s)) != 0 ? "SPARITO" : s);
		ok = 0;
	}
	if (get(b, s, sizeof(s)) != 0 || strcmp(s, "BBBB") != 0) {
		printf("v1-b: %s (atteso BBBB)\n", s);
		ok = 0;
	}
	if (r == 0 || e != EOPNOTSUPP)
		ok = 0;
	printf("exchange: %s\n", ok ? "OK" : "DIFETTO");
	return (!ok);
}

static int
noreplace(const char *dir, int n)
{
	char s[1024], t[1024], c[64];
	int i, r, e, fd, st, bad = 0, won = 0, lost = 0;
	pid_t p;

	snprintf(s, sizeof(s), "%s/v1-src", dir);
	snprintf(t, sizeof(t), "%s/v1-dst", dir);
	for (i = 0; i < n; i++) {
		put(s, "SRC");
		unlink(t);
		if ((p = fork()) == 0) {	/* the racing create of the target */
			fd = open(t, O_WRONLY | O_CREAT | O_EXCL, 0644);
			if (fd < 0)
				_exit(1);
			if (write(fd, "DST", 3) != 3)
				_exit(2);
			close(fd);
			_exit(0);
		}
		r = renameat2(AT_FDCWD, s, AT_FDCWD, t, AT_RENAME_NOREPLACE);
		e = errno;
		waitpid(p, &st, 0);
		if (r == 0)
			won++;
		else if (e == EEXIST)
			lost++;
		else
			errx(1, "renameat2: %s", strerror(e));
		/* the child created the target and the rename still succeeded afterwards: replaced */
		if (WIFEXITED(st) && WEXITSTATUS(st) == 0 && r == 0 && get(t, c, sizeof(c)) == 0 &&
		    strcmp(c, "SRC") == 0) {
			bad++;
			printf("giro %d: il file creato dal figlio e' stato sostituito\n", i);
		}
		unlink(s);
	}
	printf("noreplace: %d giri, rename riusciti %d, EEXIST %d, sostituzioni %d: %s\n", n, won, lost, bad,
	    bad ? "DIFETTO" : "OK");
	return (bad != 0);
}

static int
readdir_small(const char *dir)
{
	char buf[8];
	off_t base = 0;
	ssize_t r;
	int fd, e;

	if ((fd = open(dir, O_RDONLY | O_DIRECTORY)) < 0)
		err(1, "%s", dir);
	r = getdirentries(fd, buf, sizeof(buf), &base);
	e = errno;
	printf("getdirentries(8 byte) = %zd (%s)\n", r, r < 0 ? strerror(e) : "nessun errore");
	close(fd);
	printf("readdir: %s\n", r < 0 && e == EINVAL ? "OK" : "DIFETTO");
	return (!(r < 0 && e == EINVAL));
}

int
main(int argc, char **argv)
{
	if (argc >= 3 && strcmp(argv[1], "exchange") == 0)
		return (exchange(argv[2]));
	if (argc >= 3 && strcmp(argv[1], "noreplace") == 0)
		return (noreplace(argv[2], argc > 3 ? atoi(argv[3]) : 2000));
	if (argc >= 3 && strcmp(argv[1], "readdir") == 0)
		return (readdir_small(argv[2]));
	errx(2, "v1prova exchange|noreplace|readdir <dir> [n]");
}
