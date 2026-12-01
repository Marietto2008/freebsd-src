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
 * hammer2be: boot environments on a HAMMER2 root (D12).
 *
 * A boot environment is a PFS of the root volume called ROOT or
 * ROOT.<name>.  The loader boots the PFS named by hammer2_be in
 * /efi/freebsd/loader.env on the ESP, else ROOT.  A one-shot boot goes
 * through the NextLoaderEnv UEFI variable, which the loader deletes when it
 * reads it.
 *
 * loader.env is parsed like a kernel command line (boot_parse_cmdline()):
 * it does not remove quotes, so the value is written bare, and BE names are
 * limited to characters that need none.
 */

#include <sys/param.h>
#include <sys/ioctl.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <sys/uio.h>

#include <fs/hammer2/hammer2_disk.h>
#include <fs/hammer2/hammer2_ioctl.h>

#include <ctype.h>
#include <err.h>
#include <errno.h>
#include <efivar.h>
#include <fcntl.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sysexits.h>
#include <unistd.h>

#define	BE_ROOT		"ROOT"
#define	ENV_DIR		"/efi/freebsd"
#define	ENV_FILE	ENV_DIR "/loader.env"
#define	ENV_NEXT	ENV_DIR "/loader.env.next"
#define	ENV_VAR		"hammer2_be="
#define	FREEBSD_GUID	"cfee69ad-a0de-47a9-93a8-f63106f8ae99"
#define	NEXT_VAR	"NextLoaderEnv"

static const char *esp = "/boot/efi";
static char volspec[MNAMELEN];		/* the root volume, before '@' */
static char runpfs[NAME_MAX + 1];	/* the running BE */

static void
usage(void)
{
	fprintf(stderr,
	    "usage: hammer2be [-E esp] list\n"
	    "       hammer2be create [-e source] name\n"
	    "       hammer2be [-E esp] activate [-t] name\n"
	    "       hammer2be [-E esp] destroy name\n"
	    "       hammer2be [-E esp] rename old new\n"
	    "       hammer2be mount name [directory]\n"
	    "       hammer2be umount [-f] name\n");
	exit(EX_USAGE);
}

/*
 * The PFS of a BE: "ROOT" and "ROOT.<x>" as given, anything else becomes
 * "ROOT.<x>".  Only [A-Za-z0-9._-], see the comment at the top.
 */
static void
be_pfs(const char *arg, char *pfs)
{
	const char *p;

	if (strcmp(arg, BE_ROOT) == 0 ||
	    strncmp(arg, BE_ROOT ".", sizeof(BE_ROOT)) == 0)
		strlcpy(pfs, arg, NAME_MAX + 1);
	else if (snprintf(pfs, NAME_MAX + 1, "%s.%s", BE_ROOT, arg) >
	    NAME_MAX)
		errx(EX_USAGE, "%s: name too long", arg);
	if (strcmp(pfs, BE_ROOT ".") == 0)
		errx(EX_USAGE, "empty boot environment name");
	for (p = pfs; *p != '\0'; p++)
		if (!isalnum((unsigned char)*p) && *p != '.' && *p != '_' &&
		    *p != '-')
			errx(EX_USAGE, "%s: only letters, digits, '.', '_' "
			    "and '-' are allowed in a boot environment name",
			    arg);
}

static bool
is_be(const char *pfs)
{
	return (strcmp(pfs, BE_ROOT) == 0 ||
	    strncmp(pfs, BE_ROOT ".", sizeof(BE_ROOT)) == 0);
}

/* The root must be HAMMER2: remember its volume and its PFS. */
static void
root_info(void)
{
	struct statfs sf;
	char *at;

	if (statfs("/", &sf) != 0)
		err(EX_OSERR, "statfs /");
	if (strcmp(sf.f_fstypename, "hammer2") != 0)
		errx(EX_UNAVAILABLE, "the root file system is %s, not hammer2",
		    sf.f_fstypename);
	at = strrchr(sf.f_mntfromname, '@');
	if (at == NULL)
		errx(EX_SOFTWARE, "root mounted from %s: no PFS name",
		    sf.f_mntfromname);
	strlcpy(runpfs, at + 1, sizeof(runpfs));
	*at = '\0';
	strlcpy(volspec, sf.f_mntfromname, sizeof(volspec));
}

static int
h2_fd(const char *path)
{
	struct hammer2_ioc_version v;
	int fd;

	fd = open(path, O_RDONLY);
	if (fd < 0)
		err(EX_OSERR, "%s", path);
	if (ioctl(fd, HAMMER2IOC_VERSION_GET, &v) < 0)
		errx(EX_SOFTWARE, "%s is not on a hammer2 file system", path);
	return (fd);
}

static bool
pfs_exists(int fd, const char *pfs)
{
	hammer2_ioc_pfs_t p;

	memset(&p, 0, sizeof(p));
	strlcpy(p.name, pfs, sizeof(p.name));
	return (ioctl(fd, HAMMER2IOC_PFS_LOOKUP, &p) == 0);
}

/* Mount point of PFS pfs of the root volume, or NULL. */
static const char *
pfs_mountpoint(const char *pfs)
{
	static char mp[MNAMELEN];
	struct statfs *sf;
	char spec[MNAMELEN];
	int i, n;

	snprintf(spec, sizeof(spec), "%s@%s", volspec, pfs);
	n = getmntinfo(&sf, MNT_NOWAIT);
	for (i = 0; i < n; i++) {
		if (strcmp(sf[i].f_fstypename, "hammer2") == 0 &&
		    strcmp(sf[i].f_mntfromname, spec) == 0) {
			strlcpy(mp, sf[i].f_mntonname, sizeof(mp));
			return (mp);
		}
	}
	return (NULL);
}

static void
h2_mount(const char *pfs, const char *dir)
{
	struct iovec iov[8];
	char spec[MNAMELEN], errmsg[255];

	snprintf(spec, sizeof(spec), "%s@%s", volspec, pfs);
	errmsg[0] = '\0';
	iov[0].iov_base = __DECONST(char *, "fstype");
	iov[1].iov_base = __DECONST(char *, "hammer2");
	iov[2].iov_base = __DECONST(char *, "fspath");
	iov[3].iov_base = __DECONST(char *, dir);
	iov[4].iov_base = __DECONST(char *, "from");
	iov[5].iov_base = spec;
	iov[6].iov_base = __DECONST(char *, "errmsg");
	iov[7].iov_base = errmsg;
	for (int i = 0; i < 8; i++)
		iov[i].iov_len = strlen(iov[i].iov_base) + 1;
	iov[7].iov_len = sizeof(errmsg);
	if (nmount(iov, 8, 0) != 0)
		err(EX_OSERR, "mount %s on %s%s%s", spec, dir,
		    errmsg[0] != '\0' ? ": " : "", errmsg);
}

/*
 * ESP
 */

static void
esp_check(void)
{
	struct statfs sf;

	if (statfs(esp, &sf) != 0 || strcmp(sf.f_fstypename, "msdosfs") != 0 ||
	    strcmp(sf.f_mntonname, esp) != 0)
		errx(EX_UNAVAILABLE, "no ESP (msdosfs) mounted on %s; use -E",
		    esp);
}

/* hammer2_be in the env file path on the ESP, or "" if none. */
static void
env_read(const char *path, char *pfs)
{
	char full[MAXPATHLEN], line[512], *tok, *p;
	FILE *f;

	pfs[0] = '\0';
	snprintf(full, sizeof(full), "%s%s", esp, path);
	f = fopen(full, "r");
	if (f == NULL)
		return;
	while (fgets(line, sizeof(line), f) != NULL) {
		for (p = line; (tok = strsep(&p, " \t\r\n")) != NULL;)
			if (strncmp(tok, ENV_VAR, sizeof(ENV_VAR) - 1) == 0)
				strlcpy(pfs, tok + sizeof(ENV_VAR) - 1,
				    NAME_MAX + 1);
	}
	fclose(f);
}

/*
 * Set hammer2_be in the env file path on the ESP, keeping its other lines.
 *
 * FAT has no atomic rename: msdosfs removes the target before it renames
 * the source, and a crash in between leaves no loader.env at all (the
 * loader then boots ROOT, not the BE asked for) and a lost cluster that
 * stops the boot at fsck (V6, P5).  So the file always has ENV_SIZE bytes,
 * padded with newlines, which boot_parse_cmdline() skips, and an update
 * rewrites it in place: no cluster is allocated or freed, and the content
 * is a single sector write.  Only the first write, of a missing file or of
 * one of another size, goes through a temporary file and rename.
 */
#define	ENV_SIZE	512

static void
env_write(const char *path, const char *pfs)
{
	char full[MAXPATHLEN], tmp[MAXPATHLEN], dir[MAXPATHLEN], line[512];
	char buf[ENV_SIZE];
	struct stat st;
	size_t len, n;
	FILE *in;
	int fd;

	snprintf(dir, sizeof(dir), "%s%s", esp, ENV_DIR);
	if (mkdir(dir, 0755) != 0 && errno != EEXIST) {
		/* make the parent first: <esp>/efi */
		snprintf(tmp, sizeof(tmp), "%s/efi", esp);
		if ((mkdir(tmp, 0755) != 0 && errno != EEXIST) ||
		    mkdir(dir, 0755) != 0)
			err(EX_CANTCREAT, "%s", dir);
	}
	snprintf(full, sizeof(full), "%s%s", esp, path);

	/* the new content: the other lines, then hammer2_be */
	len = 0;
	in = fopen(full, "r");
	if (in != NULL) {
		while (fgets(line, sizeof(line), in) != NULL) {
			if (line[0] == '\n' ||
			    strncmp(line, ENV_VAR, sizeof(ENV_VAR) - 1) == 0)
				continue;
			n = strlen(line);
			if (len + n > sizeof(buf))
				errx(EX_DATAERR, "%s is larger than %d bytes",
				    full, ENV_SIZE);
			memcpy(buf + len, line, n);
			len += n;
		}
		fclose(in);
	}
	n = snprintf(line, sizeof(line), "%s%s\n", ENV_VAR, pfs);
	if (len + n > sizeof(buf))
		errx(EX_DATAERR, "%s would be larger than %d bytes", full,
		    ENV_SIZE);
	memcpy(buf + len, line, n);
	len += n;
	memset(buf + len, '\n', sizeof(buf) - len);

	if (stat(full, &st) == 0 && st.st_size == ENV_SIZE) {
		fd = open(full, O_WRONLY);
		if (fd < 0)
			err(EX_IOERR, "%s", full);
		if (pwrite(fd, buf, sizeof(buf), 0) != sizeof(buf) ||
		    fsync(fd) != 0)
			err(EX_IOERR, "%s", full);
		close(fd);
		return;
	}
	snprintf(tmp, sizeof(tmp), "%s.tmp", full);
	fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC, 0644);
	if (fd < 0 || write(fd, buf, sizeof(buf)) != sizeof(buf) ||
	    fsync(fd) != 0)
		err(EX_IOERR, "%s", tmp);
	close(fd);
	if (rename(tmp, full) != 0)
		err(EX_IOERR, "rename %s", full);
	fd = open(dir, O_RDONLY | O_DIRECTORY);
	if (fd < 0 || fsync(fd) != 0)
		err(EX_IOERR, "fsync %s", dir);
	close(fd);
}

/* The PFS the one-shot boot will use, or "" if none is pending. */
static void
next_read(char *pfs)
{
	efi_guid_t guid;
	uint8_t *data;
	size_t len;
	uint32_t attr;

	pfs[0] = '\0';
	if (efi_variables_supported() == 0 ||
	    efi_str_to_guid(FREEBSD_GUID, &guid) != 0)
		return;
	/* efi_get_variable() returns 1 on success, unlike efi_set_variable() */
	if (efi_get_variable(guid, NEXT_VAR, &data, &len, &attr) <= 0)
		return;
	if (len == strlen(ENV_NEXT) &&
	    memcmp(data, ENV_NEXT, len) == 0)
		env_read(ENV_NEXT, pfs);
}

static void
next_set(bool on)
{
	efi_guid_t guid;

	if (efi_variables_supported() == 0) {
		if (!on)
			return;
		errx(EX_UNAVAILABLE, "UEFI variables are not available: "
		    "no one-shot boot");
	}
	if (efi_str_to_guid(FREEBSD_GUID, &guid) != 0)
		errx(EX_SOFTWARE, "bad GUID");
	if (on) {
		if (efi_set_variable(guid, NEXT_VAR,
		    __DECONST(uint8_t *, ENV_NEXT), strlen(ENV_NEXT),
		    EFI_VARIABLE_NON_VOLATILE | EFI_VARIABLE_BOOTSERVICE_ACCESS |
		    EFI_VARIABLE_RUNTIME_ACCESS) != 0)	/* the ioctl's 0 */
			err(EX_OSERR, "set %s", NEXT_VAR);
	} else
		(void)efi_del_variable(guid, NEXT_VAR);
}

/* The PFS of the next normal boot (loader.env, else ROOT). */
static void
reboot_pfs(char *pfs)
{
	env_read(ENV_FILE, pfs);
	if (pfs[0] == '\0')
		strlcpy(pfs, BE_ROOT, NAME_MAX + 1);
}

/*
 * Commands
 */

static int
cmd_list(void)
{
	hammer2_ioc_pfs_t p;
	char rb[NAME_MAX + 1], nx[NAME_MAX + 1], act[4];
	const char *mp;
	int fd, n;

	esp_check();
	reboot_pfs(rb);
	next_read(nx);
	fd = h2_fd("/");
	printf("%-24s %-6s %s\n", "BE", "Active", "Mountpoint");
	memset(&p, 0, sizeof(p));
	while ((p.name_key = p.name_next) != (hammer2_key_t)-1) {
		if (ioctl(fd, HAMMER2IOC_PFS_GET, &p) < 0)
			err(EX_OSERR, "HAMMER2IOC_PFS_GET");
		if (!is_be(p.name))
			continue;
		n = 0;
		if (strcmp(p.name, runpfs) == 0)
			act[n++] = 'N';
		if (strcmp(p.name, rb) == 0)
			act[n++] = 'R';
		if (strcmp(p.name, nx) == 0)
			act[n++] = 'T';
		act[n] = '\0';
		mp = pfs_mountpoint(p.name);
		printf("%-24s %-6s %s\n", p.name, n != 0 ? act : "-",
		    mp != NULL ? mp : "-");
	}
	close(fd);
	return (0);
}

/* Snapshot PFS src as dst, mounting src for the time it takes. */
static void
snapshot(const char *src, const char *dst)
{
	hammer2_ioc_pfs_t p;
	char tmpdir[] = "/tmp/hammer2be.XXXXXX";
	const char *mp;
	bool mounted = false;
	int fd;

	mp = strcmp(src, runpfs) == 0 ? "/" : pfs_mountpoint(src);
	if (mp == NULL) {
		if (mkdtemp(tmpdir) == NULL)
			err(EX_CANTCREAT, "%s", tmpdir);
		h2_mount(src, tmpdir);
		mp = tmpdir;
		mounted = true;
	}
	fd = h2_fd(mp);
	memset(&p, 0, sizeof(p));
	strlcpy(p.name, dst, sizeof(p.name));
	if (ioctl(fd, HAMMER2IOC_PFS_SNAPSHOT, &p) < 0)
		err(EX_OSERR, "snapshot of %s as %s", src, dst);
	close(fd);
	if (mounted) {
		if (unmount(tmpdir, 0) != 0)
			warn("unmount %s", tmpdir);
		else
			(void)rmdir(tmpdir);
	}
}

static int
cmd_create(int argc, char **argv)
{
	char dst[NAME_MAX + 1], src[NAME_MAX + 1];
	int ch, fd;

	strlcpy(src, runpfs, sizeof(src));
	while ((ch = getopt(argc, argv, "e:")) != -1) {
		switch (ch) {
		case 'e':
			be_pfs(optarg, src);
			break;
		default:
			usage();
		}
	}
	argc -= optind;
	argv += optind;
	if (argc != 1)
		usage();
	be_pfs(argv[0], dst);
	fd = h2_fd("/");
	if (!pfs_exists(fd, src))
		errx(EX_DATAERR, "%s: no such boot environment", src);
	if (pfs_exists(fd, dst))
		errx(EX_DATAERR, "%s already exists", dst);
	close(fd);
	snapshot(src, dst);
	printf("created %s from %s\n", dst, src);
	return (0);
}

static int
cmd_activate(int argc, char **argv)
{
	char pfs[NAME_MAX + 1];
	bool once = false;
	int ch, fd;

	while ((ch = getopt(argc, argv, "t")) != -1) {
		switch (ch) {
		case 't':
			once = true;
			break;
		default:
			usage();
		}
	}
	argc -= optind;
	argv += optind;
	if (argc != 1)
		usage();
	be_pfs(argv[0], pfs);
	esp_check();
	fd = h2_fd("/");
	if (!pfs_exists(fd, pfs))
		errx(EX_DATAERR, "%s: no such boot environment", pfs);
	close(fd);
	if (once) {
		env_write(ENV_NEXT, pfs);
		next_set(true);
		printf("%s will be used for the next boot only\n", pfs);
	} else {
		env_write(ENV_FILE, pfs);
		next_set(false);	/* a pending one-shot would win */
		printf("%s will be used from the next boot\n", pfs);
	}
	return (0);
}

/* A BE that is running, chosen for a boot, or mounted must stay. */
static void
check_unused(const char *pfs)
{
	char rb[NAME_MAX + 1], nx[NAME_MAX + 1];
	const char *mp;

	if (strcmp(pfs, runpfs) == 0)
		errx(EX_DATAERR, "%s is the running boot environment", pfs);
	esp_check();
	reboot_pfs(rb);
	if (strcmp(pfs, rb) == 0)
		errx(EX_DATAERR, "%s is active for the next boots", pfs);
	next_read(nx);
	if (strcmp(pfs, nx) == 0)
		errx(EX_DATAERR, "%s is set for the next boot", pfs);
	if ((mp = pfs_mountpoint(pfs)) != NULL)
		errx(EX_DATAERR, "%s is mounted on %s", pfs, mp);
}

static void
destroy(const char *pfs)
{
	hammer2_ioc_pfs_t p;
	int fd;

	fd = h2_fd("/");
	memset(&p, 0, sizeof(p));
	strlcpy(p.name, pfs, sizeof(p.name));
	if (ioctl(fd, HAMMER2IOC_PFS_DELETE, &p) < 0)
		err(EX_OSERR, "destroy %s", pfs);
	close(fd);
}

static int
cmd_destroy(int argc, char **argv)
{
	char pfs[NAME_MAX + 1];
	int fd;

	if (argc != 2)
		usage();
	be_pfs(argv[1], pfs);
	fd = h2_fd("/");
	if (!pfs_exists(fd, pfs))
		errx(EX_DATAERR, "%s: no such boot environment", pfs);
	close(fd);
	if (strcmp(pfs, BE_ROOT) == 0)
		errx(EX_DATAERR, "%s is the default boot environment", pfs);
	check_unused(pfs);
	destroy(pfs);
	printf("destroyed %s\n", pfs);
	return (0);
}

static int
cmd_rename(int argc, char **argv)
{
	char old[NAME_MAX + 1], new[NAME_MAX + 1];
	int fd;

	if (argc != 3)
		usage();
	be_pfs(argv[1], old);
	be_pfs(argv[2], new);
	if (strcmp(old, BE_ROOT) == 0)
		errx(EX_DATAERR, "%s is the default boot environment", old);
	fd = h2_fd("/");
	if (!pfs_exists(fd, old))
		errx(EX_DATAERR, "%s: no such boot environment", old);
	if (pfs_exists(fd, new))
		errx(EX_DATAERR, "%s already exists", new);
	close(fd);
	check_unused(old);
	/* no rename ioctl: a snapshot under the new name, then destroy */
	snapshot(old, new);
	destroy(old);
	printf("renamed %s to %s\n", old, new);
	return (0);
}

static int
cmd_mount(int argc, char **argv)
{
	char pfs[NAME_MAX + 1], tmpdir[] = "/tmp/be_mount.XXXXXX";
	const char *dir, *mp;
	int fd;

	if (argc != 2 && argc != 3)
		usage();
	be_pfs(argv[1], pfs);
	fd = h2_fd("/");
	if (!pfs_exists(fd, pfs))
		errx(EX_DATAERR, "%s: no such boot environment", pfs);
	close(fd);
	if ((mp = pfs_mountpoint(pfs)) != NULL ||
	    (mp = strcmp(pfs, runpfs) == 0 ? "/" : NULL) != NULL)
		errx(EX_DATAERR, "%s is mounted on %s", pfs, mp);
	if (argc == 3)
		dir = argv[2];
	else if ((dir = mkdtemp(tmpdir)) == NULL)
		err(EX_CANTCREAT, "%s", tmpdir);
	h2_mount(pfs, dir);
	printf("%s\n", dir);
	return (0);
}

static int
cmd_umount(int argc, char **argv)
{
	char pfs[NAME_MAX + 1];
	const char *mp;
	int ch, flags = 0;

	while ((ch = getopt(argc, argv, "f")) != -1) {
		switch (ch) {
		case 'f':
			flags = MNT_FORCE;
			break;
		default:
			usage();
		}
	}
	argc -= optind;
	argv += optind;
	if (argc != 1)
		usage();
	be_pfs(argv[0], pfs);
	if (strcmp(pfs, runpfs) == 0)
		errx(EX_DATAERR, "%s is the running boot environment", pfs);
	if ((mp = pfs_mountpoint(pfs)) == NULL)
		errx(EX_DATAERR, "%s is not mounted", pfs);
	if (unmount(mp, flags) != 0)
		err(EX_OSERR, "unmount %s", mp);
	return (0);
}

int
main(int argc, char **argv)
{
	int ch;

	while ((ch = getopt(argc, argv, "+E:")) != -1) {
		switch (ch) {
		case 'E':
			esp = optarg;
			break;
		default:
			usage();
		}
	}
	argc -= optind;
	argv += optind;
	if (argc < 1)
		usage();
	optind = 1;
	optreset = 1;
	root_info();
	if (strcmp(argv[0], "list") == 0)
		return (cmd_list());
	if (strcmp(argv[0], "create") == 0)
		return (cmd_create(argc, argv));
	if (strcmp(argv[0], "activate") == 0)
		return (cmd_activate(argc, argv));
	if (strcmp(argv[0], "destroy") == 0)
		return (cmd_destroy(argc, argv));
	if (strcmp(argv[0], "rename") == 0)
		return (cmd_rename(argc, argv));
	if (strcmp(argv[0], "mount") == 0)
		return (cmd_mount(argc, argv));
	if (strcmp(argv[0], "umount") == 0 || strcmp(argv[0], "unmount") == 0)
		return (cmd_umount(argc, argv));
	usage();
}
