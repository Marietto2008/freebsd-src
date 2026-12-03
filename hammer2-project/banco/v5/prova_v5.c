/* V5: iscsi_crc32() del vendor contro calculate_crc32c() di libkern (tabelle) e sse42_crc32c(), bit per bit. */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
uint32_t iscsi_crc32(const void *, size_t);
uint32_t calculate_crc32c(uint32_t, const unsigned char *, unsigned int);
uint32_t sse42_crc32c(uint32_t, const unsigned char *, unsigned);
static uint32_t k_tab(const void *b, size_t n) { return ~calculate_crc32c(~0U, b, n); }
static uint32_t k_sse(const void *b, size_t n) { return ~sse42_crc32c(~0U, b, n); }
int main(int argc, char **argv) {
	const char *v = "123456789"; long diff = 0, n; int z;
	printf("vettore standard: vendor %08x tabelle %08x sse42 %08x (atteso e3069283)\n",
	    iscsi_crc32(v, 9), k_tab(v, 9), k_sse(v, 9));
	if (iscsi_crc32(v, 9) != 0xe3069283 || k_tab(v, 9) != 0xe3069283 || k_sse(v, 9) != 0xe3069283) diff++;
	unsigned char *buf = malloc(70000 + 16);
	srandom(20261130);
	for (n = 0; n < 200000; n++) {
		size_t len = (n % 4 == 0) ? (size_t)(random() % 70001) : (size_t)(random() % 600);
		size_t off = random() % 16;
		for (size_t i = 0; i < len; i++) buf[off + i] = random();
		uint32_t a = iscsi_crc32(buf + off, len), b = k_tab(buf + off, len), c = k_sse(buf + off, len);
		if (a != b || a != c) { if (diff < 5) printf("DIVERSO len %zu off %zu: %08x %08x %08x\n", len, off, a, b, c); diff++; }
	}
	printf("buffer casuali: %ld prove, %ld differenze\n", n, diff);
	if (argc > 1) {	/* intestazioni vere: immagine, offset della partizione */
		int fd = open(argv[1], O_RDONLY); long long base = atoll(argv[2]);
		unsigned char *h = malloc(65536);
		for (z = 0; z < 4; z++) {
			if (pread(fd, h, 65536, base + (long long)z * 2147483648LL) != 65536) { printf("zona %d: lettura corta\n", z); continue; }
			uint64_t magic; memcpy(&magic, h, 8);
			uint32_t s0, s1, vh; memcpy(&s0, h + 0x1e0 + 7 * 4, 4); memcpy(&s1, h + 0x1e0 + 6 * 4, 4); memcpy(&vh, h + 0xfffc, 4);
			printf("zona %d: magic %016llx sect0 %s/%s sect1 %s/%s vh %s/%s\n", z, (unsigned long long)magic,
			    k_tab(h, 508) == s0 ? "ok" : "NO", k_sse(h, 508) == s0 ? "ok" : "NO",
			    k_tab(h + 512, 512) == s1 ? "ok" : "NO", k_sse(h + 512, 512) == s1 ? "ok" : "NO",
			    k_tab(h, 65532) == vh ? "ok" : "NO", k_sse(h, 65532) == vh ? "ok" : "NO");
		}
	}
	return diff != 0;
}
