/*-
 * SPDX-License-Identifier: BSD-3-Clause
 *
 * Copyright (c) 2019 Tomohiro Kusumi <tkusumi@netbsd.org>
 * Copyright (c) 2019 The DragonFly Project
 * All rights reserved.
 *
 * This code is derived from software contributed to The DragonFly Project
 * by Matthew Dillon <dillon@dragonflybsd.org>
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions
 * are met:
 *
 * 1. Redistributions of source code must retain the above copyright
 *    notice, this list of conditions and the following disclaimer.
 * 2. Redistributions in binary form must reproduce the above copyright
 *    notice, this list of conditions and the following disclaimer in
 *    the documentation and/or other materials provided with the
 *    distribution.
 * 3. Neither the name of The DragonFly Project nor the names of its
 *    contributors may be used to endorse or promote products derived
 *    from this software without specific, prior written permission.
 *
 * THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
 * ``AS IS'' AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
 * LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS
 * FOR A PARTICULAR PURPOSE ARE DISCLAIMED.  IN NO EVENT SHALL THE
 * COPYRIGHT HOLDERS OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT,
 * INCIDENTAL, SPECIAL, EXEMPLARY OR CONSEQUENTIAL DAMAGES (INCLUDING,
 * BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
 * LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED
 * AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
 * OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT
 * OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF
 * SUCH DAMAGE.
 */

#include <unistd.h>
#include <err.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <limits.h>
#include <errno.h>

#include "fsck_hammer2.h"

int DebugOpt;
int ForceOpt;
int VerboseOpt;
int QuietOpt;
int CountEmpty;
int ScanBest;
int ScanPFS;
int PrintPFS;
int NumPFSNames;
char **PFSNames;
long BlockrefCacheCount = -1;

static void
init_pfs_names(const char *names)
{
	char *name, *h, *p;
	int siz = 32;

	PFSNames = calloc(siz, sizeof(char *));
	p = strdup(names);
	h = p;

	while ((name = p) != NULL) {
		p = strchr(p, ',');
		if (p)
			*p++ = 0;
		if (strlen(name)) {
			if (NumPFSNames > siz - 1) {
				siz *= 2;
				PFSNames = realloc(PFSNames,
				    siz * sizeof(char *));
			}
			PFSNames[NumPFSNames++] = strdup(name);
		}
	}
	free(h);

	if (DebugOpt) {
		int i;
		for (i = 0; i < NumPFSNames; i++)
			printf("PFSNames[%d]=\"%s\"\n", i, PFSNames[i]);
	}
}

static void
cleanup_pfs_names(void)
{
	int i;

	for (i = 0; i < NumPFSNames; i++)
		free(PFSNames[i]);
	free(PFSNames);
}

static void
usage(void)
{
	fprintf(stderr, "fsck_hammer2 [-f] [-v] [-q] [-e] [-b] [-s] [-P] "
	    "[-l pfs_names] [-c cache_count] special ...\n"
	    "fsck_hammer2 -p | -C | -B | -F [-fny] special ...\n");
	exit(1);
}

int
main(int ac, char **av)
{
	/*
	 * fsck(8)'s checker contract: -F says whether a foreground check is
	 * needed, -p (or -C) is the boot-time check, -B the check of a mounted
	 * file system, and -y/-n answer questions that this checker, which never
	 * repairs, does not ask.  -F always exits 0: crash recovery runs in the
	 * kernel when the file system is mounted read-write.  -p and -B check
	 * only the volume headers (check_volume_headers()); the full scan of the
	 * blockref trees is the default without them.
	 */
	enum { FULL, PREEN, BACKGROUND, FGQUERY } mode = FULL;
	int i, ch, ncopies, valid, rv = 0;

	while ((ch = getopt(ac, av, "dfvqebsPl:c:pCBFyn")) != -1) {
		switch(ch) {
		case 'd':
			DebugOpt++;
			break;
		case 'f':
			ForceOpt = 1;
			break;
		case 'v':
			if (QuietOpt)
				--QuietOpt;
			else
				++VerboseOpt;
			break;
		case 'q':
			if (VerboseOpt)
				--VerboseOpt;
			else
				++QuietOpt;
			break;
		case 'e':
			CountEmpty = 1;
			break;
		case 'b':
			ScanBest = 1;
			break;
		case 's':
			ScanPFS = 1;
			break;
		case 'p':
		case 'C':
			if (mode != FGQUERY)
				mode = PREEN;
			break;
		case 'B':
			if (mode != FGQUERY)
				mode = BACKGROUND;
			break;
		case 'F':
			mode = FGQUERY;
			break;
		case 'y':
		case 'n':
			break;
		case 'P':
			PrintPFS = 1;
			break;
		case 'l':
			init_pfs_names(optarg);
			break;
		case 'c':
			errno = 0;
			BlockrefCacheCount = strtol(optarg, NULL, 10);
			if (errno == ERANGE &&
			    (BlockrefCacheCount == LONG_MIN ||
			     BlockrefCacheCount == LONG_MAX)) {
				perror("strtol");
				exit(1);
			}
			break;
		default:
			usage();
			/* not reached */
			break;
		}
	}

	ac -= optind;
	av += optind;
	if (ac < 1) {
		usage();
		/* not reached */
	}

	if (mode == FGQUERY)
		return (0);

	for (i = 0; i < ac; i++) {
		char *spec, *pfs;

		if (ac != 1)
			printf("%s\n", av[i]);
		/*
		 * fsck(8) passes the fstab(5) spec, which for hammer2 is
		 * "vol[:vol...][@pfs]" (hammer2(4)): check its volumes.
		 */
		if ((spec = strdup(av[i])) == NULL)
			err(1, "strdup");
		if ((pfs = strchr(spec, '@')) != NULL)
			*pfs = '\0';
		if (mode == PREEN || mode == BACKGROUND) {
			/* fsck(8) exit codes: 8 = check failed, run it by hand */
			valid = check_volume_headers(spec, &ncopies);
			if (valid < 0) {
				printf("%s: CANNOT READ THE VOLUME HEADERS\n",
				    av[i]);
				rv = 8;
			} else if (valid == 0) {
				printf("%s: NO VALID VOLUME HEADER (of %d)\n",
				    av[i], ncopies);
				rv = 8;
			} else {
				printf("%s: %d of %d volume headers valid\n",
				    av[i], valid, ncopies);
				/* fsck -f: also the full scan */
				if (ForceOpt && test_hammer2(spec) == -1)
					rv = 8;
			}
			free(spec);
			continue;
		}
		if (test_hammer2(spec) == -1)
			exit(1);
		free(spec);
		if (i != ac - 1)
			printf("----------------------------------------"
			       "----------------------------------------\n");
	}

	cleanup_pfs_names();

	return (rv);
}
