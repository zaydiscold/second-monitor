// deepest stack use of one library, and what happens after traps, on many threads
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <zlib.h>
typedef uint64_t (*Pack)(const uint8_t *, size_t, uint64_t, uint64_t, uint64_t, uint8_t *, size_t, uint8_t *, size_t);
static Pack pack; static int (*code)(void); static const char *(*msg)(void);
static uint8_t *img; static atomic_long wrong, traps;
static uint32_t x = 1; static uint32_t rn(void) { x ^= x << 13; x ^= x >> 17; x ^= x << 5; return x; }
static void *deep(void *a) { static uint8_t z[1 << 20], o[1 << 20]; for (int k = 0; k < 40; k++) { for (int i = 0; i < 512 * 64 * 4; i++) img[i] = k % 4 == 0 ? rn() : k % 4 == 1 ? rn() % 3 * 40 : k % 4 == 2 ? __builtin_ctz(rn() | 1 << 20) * 11 : i / 97; pack(img, 512 * 64 * 4, 2048, 512, 64, z, sizeof z, o, sizeof o); } return 0; }
static int ok(uint64_t got, const uint8_t *o, const uint8_t *s, int n) { uint8_t *b = malloc(n + 1); z_stream z = {.next_in = (Bytef *)o, .avail_in = got, .next_out = b, .avail_out = n + 1}; inflateInit2(&z, -15); int r = inflate(&z, Z_FINISH), k = r == Z_STREAM_END && (int)z.total_out == n; inflateEnd(&z); for (int i = 0; k && i < n; i += 4) k = b[i] == s[i + 2] && b[i + 2] == s[i] && b[i + 3] == 255; free(b); return k; }
int main(int c, char **v) {
    void *l = dlopen(v[1], 2); pack = (Pack)dlsym(l, "sm_pack"); code = (void *)dlsym(l, "blood_last_trap_code"); msg = (void *)dlsym(l, "blood_last_trap_msg"); img = malloc(1 << 20);
    size_t sz = 1 << 20; uint8_t *st = mmap(0, sz, 3, MAP_ANON | MAP_PRIVATE, -1, 0);
    for (int pass = 0; pass < 2; pass++) { memset(st, 0xA5, sz); pthread_attr_t a; pthread_attr_init(&a); pthread_attr_setstack(&a, st, sz); pthread_t t; pthread_create(&t, &a, deep, 0); pthread_join(t, 0); size_t i = 0; while (i < sz && st[i] == 0xA5) i++; printf("stack touched: %zu bytes (thread start included)\n", sz - i); }
    dispatch_apply(20000, dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^(size_t i) {
        uint8_t *z = malloc(3 * 16384 + 8), *o = malloc(17000), *s = malloc(16384); for (int k = 0; k < 16384; k++) s[k] = (uint8_t)((k >> 6) * (i | 1) >> (k & 3)) ;
        uint64_t g; switch (i % 6) { case 0: g = pack(NULL, 16384, 256, 64, 64, z, 3 * 16384 + 8, o, 17000); break; case 1: g = pack(s, 16384, 256, 64, 64, s, 16384, o, 17000); break; case 2: g = pack(s, 16384, 256, 64, 64, z, 3 * 16384 + 8, z + 100, 17000); break; case 3: g = pack((void *)~0xffull, 16384, 256, 64, 64, z, 49160, o, 17000); break; case 4: g = pack(s, 16383, 256, 64, 64, z, 49160, o, 17000); break; default: g = pack(s, 16384, 256, 64, 64, z, 49160, NULL, 17000); }
        if (g) wrong++; if (code()) traps++;
        g = pack(s, 16384, 256, 64, 64, z, 49160, o, 17000); if (!g || code() || !ok(g, o, s, 16384)) wrong++; free(z); free(o); free(s); });
    printf("after refusals and traps on GCD threads: %ld traps, %ld wrong. last message: %s\n", traps, wrong, msg() ? msg() : "-"); return wrong != 0;
}
