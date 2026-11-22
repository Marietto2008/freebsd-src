/*-
 * SPDX-License-Identifier: BSD-2-Clause
 *
 * The kernel build names each object after the base name of its source file,
 * so the HAMMER2 copy of xxhash.c would be built as xxhash.o, the object of
 * contrib/zstd's xxhash.c, and that one would be linked twice. Compiled
 * through this file, it becomes hammer2_xxhash.o. Its symbols already carry
 * their own prefix (XXH_NAMESPACE h2_ in xxhash/xxhash.h).
 */
#include "xxhash/xxhash.c"
