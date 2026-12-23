// Random and hostile tiles against four decoders: strict.h, libdeflate, Apple Compression, zlib.
//   ./fuzz LIB SECONDS THREADS STACK_KB [SEED]     exit 1 on any difference
#include "strict.h"
#include <compression.h>
#include <dlfcn.h>
#include <libdeflate.h>
#include <math.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>
#include <zlib.h>
typedef uint64_t (*Pack)(const uint8_t *, size_t, uint64_t, uint64_t, uint64_t, uint8_t *, size_t, uint8_t *, size_t);
static Pack pack; static int (*trapc)(void); static double until; static size_t page; static uint64_t seed0;
static atomic_long done, bad, kinds[24], blocks[3], ones, maxlit14, maxcl7, far;
static double now(void) { return clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1e9; }
static uint8_t *corpus[9]; static int cw[9], ch[9], nc;
typedef struct { uint64_t s; } R; static uint64_t r64(R *r) { r->s ^= r->s << 13; r->s ^= r->s >> 7; r->s ^= r->s << 17; return r->s * 0x2545F4914F6CDD1Dull; } 
#define rnd(n) (r64(&r) % (uint64_t)(n))
static uint8_t *wall(size_t n) { uint8_t *p = mmap(0, n + 2 * page, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0); mprotect(p, page, 0); mprotect(p + page + n, page, 0); return p + page; }
#define N (1 << 20)
#define ROOM (4 << 20)
static void gen(R *rp, int kind, uint32_t *t, int w, int h) {
    R r = *rp; int n = w * h; uint32_t pal[256]; for (int i = 0; i < 256; i++) pal[i] = (uint32_t)r64(&r); int k = 1 + rnd(8);
#define P(x, y) t[(y) * w + (x)]
    switch (kind) {
    case 0: for (int i = 0; i < n; i++) t[i] = pal[0]; break;
    case 1: for (int i = 0; i < n; i++) t[i] = (uint32_t)r64(&r); break;
    case 2: { // text: anti-aliased glyphs from a small font, ragged lines
        uint8_t font[40][12 * 18]; for (int g = 0; g < 40; g++) for (int i = 0; i < 216; i++) font[g][i] = rnd(3) ? 0 : (rnd(3) ? 255 : rnd(256));
        for (int i = 0; i < n; i++) t[i] = pal[0]; int gw = 5 + rnd(7), gh = 8 + rnd(10), off = rnd(20);
        for (int y = off; y < h; y += gh + 4) for (int x = rnd(30); x < w; x += gw + 1) { if (!rnd(6)) continue; if (!rnd(40)) break; int g = rnd(40); for (int j = 0; j < gh && y + j < h; j++) for (int i = 0; i < gw && x + i < w; i++) { int a = font[g][j * 12 + i]; uint32_t v = 0; for (int c = 0; c < 4; c++) { int bg = pal[0] >> 8 * c & 255, fg = pal[1] >> 8 * c & 255; v |= (uint32_t)(bg + (fg - bg) * a / 255) << 8 * c; } P(x + i, y + j) = v; } } } break;
    case 3: { int a = rnd(9), b = rnd(9), c = rnd(9), d = rnd(4); for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) P(x, y) = (uint32_t)((x * a + y * b) >> 2 & 255) << 16 | (uint32_t)((y * c + x) >> d & 255) << 8 | ((x + y * b) >> 3 & 255) | (uint32_t)rnd(256) << 24; } break;
    case 4: { // smooth photo with sensor noise
        double f = 0.01 + rnd(100) / 500.0, g = 0.01 + rnd(100) / 700.0; int z = rnd(12); for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) { uint32_t v = 0; for (int c = 0; c < 3; c++) { int q = (int)(128 + 90 * sin(x * f + c) * cos(y * g - c) + (z ? (int)rnd(z) : 0)); v |= (uint32_t)(q < 0 ? 0 : q > 255 ? 255 : q) << 8 * c; } P(x, y) = v; } } break;
    case 5: if (nc) { int f = rnd(nc), x0 = rnd(cw[f] - 64), y0 = rnd(ch[f] - 32); for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) memcpy(&P(x, y), corpus[f] + 4ull * ((uint64_t)((y0 + y) % ch[f]) * cw[f] + (x0 + x) % cw[f]), 4); } break;
    case 6: for (int i = 0; i < n; i++) t[i] = pal[rnd(k)]; break;
    case 7: { int d = (int)(rnd(2) ? 8190 + rnd(5) : 1 + rnd(9000)); for (int i = 0; i < n; i++) t[i] = i < d ? (uint32_t)r64(&r) : t[i - d]; for (int i = 0; i < n / 400; i++) t[rnd(n)] = (uint32_t)r64(&r); } break;
    case 8: { // runs around the 258 byte limit, every remainder
        for (int i = 0; i < n;) { int m = rnd(3) ? 60 + rnd(12) : 1 + rnd(200); uint32_t v = (uint32_t)r64(&r); while (m-- && i < n) t[i++] = v; } } break;
    case 9: { // Fibonacci-weighted bytes: deep trees
        uint8_t bag[4096]; int m = 0; double a = 1; int s = rnd(256); for (int i = 0; m < 4096; i++) { int q = (int)a; a *= 1.35 + rnd(40) / 100.0; while (q-- && m < 4096) bag[m++] = s + i * 7; } for (int i = 0; i < n; i++) t[i] = bag[rnd(m)] | bag[rnd(m)] << 8 | bag[rnd(m)] << 16 | (uint32_t)rnd(256) << 24; } break;
    case 10: { // unique pixels, no repeats at all: no distance codes
        uint32_t m = (uint32_t)r64(&r) | 1; for (int i = 0; i < n; i++) t[i] = ((uint32_t)i * m & 0xffffff); } break;
    case 11: { for (int i = 0; i < n; i++) t[i] = ((uint32_t)i * 2654435761u & 0xffffff); if (n > 2) t[n - 1] = t[n - 1 - (1 + rnd(n < 8192 ? n - 1 : 8191))]; } break; // exactly one match
    case 12: for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) P(x, y) = y && rnd(40) ? P(x, y - 1) : (uint32_t)r64(&r); break;
    case 13: for (int i = 0; i < n; i++) t[i] = (uint32_t)rnd(2) * 0xffffff | (uint32_t)rnd(256) << 24; break;
    case 14: { uint32_t a = (uint32_t)r64(&r), m = rnd(2) ? 0xff : rnd(2) ? 0xff00 : 0xffff; for (int i = 0; i < n; i++) t[i] = (a & ~m) | ((uint32_t)r64(&r) & m); } break; // share high or low bytes: backward reclaim
    case 15: { // mixes of the above in vertical bands
        for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) { int b = x * 5 / w; P(x, y) = b == 0 ? pal[0] : b == 1 ? (uint32_t)r64(&r) : b == 2 ? pal[(x / 3 + y) % k] : b == 3 ? (uint32_t)(x * y) : (y ? P(x, y - 1) : pal[x & 255]); } } break;
    case 16: for (int i = 0; i < n; i++) t[i] = i && rnd(1 + 40 * k) ? t[i - 1] : pal[rnd(256)]; break;
    case 17: { int s = 1 + rnd(8); for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) P(x, y) = (x / s + y / s) & 1 ? pal[0] : pal[1]; } break;
    case 18: { // geometric byte values, very skewed
        for (int i = 0; i < n; i++) { uint32_t v = 0; for (int c = 0; c < 3; c++) v |= (uint32_t)__builtin_ctzll(r64(&r) | 1ull << 30) * 9u % 256 << 8 * c; t[i] = v; } } break;
    case 19: { // each channel changes on its own clock, so parts of pixels repeat
        int a = 1 + rnd(12), b = 1 + rnd(12), c = 1 + rnd(12); uint32_t x = 0; for (int i = 0; i < n; i++) { uint32_t v = (uint32_t)r64(&r); if (!rnd(a)) x = (x & ~0xffu) | (v & 0xff); if (!rnd(b)) x = (x & ~0xff00u) | (v & 0xff00); if (!rnd(c)) x = (x & ~0xff0000u) | (v & 0xff0000); t[i] = x; } } break;
    case 20: { // copies of earlier pixels at any distance with single bytes damaged
        int d = 1 + rnd(9), o = 1 + rnd(rnd(2) ? 8200 : 40); for (int i = 0; i < n; i++) { t[i] = i >= o ? t[i - o] : (uint32_t)r64(&r); if (!rnd(d)) t[i] ^= (uint32_t)(1 + rnd(255)) << 8 * rnd(3); if (!rnd(300)) o = 1 + rnd(8200); } } break;
    case 21: { // long left-repeating runs broken by one byte, to hit the 240, 247 and 258 limits
        uint32_t x = (uint32_t)r64(&r); int m = 55 + rnd(20); for (int i = 0; i < n; i++) { if (i % m == 0) x ^= (uint32_t)(1 + rnd(255)) << 8 * rnd(3); t[i] = (i % m) ? x : x ^ 0x10101 * (uint32_t)rnd(3); if (i > n / 2 && !rnd(5)) t[i] = (uint32_t)r64(&r); } } break;
    }
    *rp = r;
}
static int same(const uint8_t *a, const uint32_t *t, size_t n) { for (size_t i = 0; i < n; i++) { uint32_t v = t[i]; if (a[4 * i] != (v >> 16 & 255) || a[4 * i + 1] != (v >> 8 & 255) || a[4 * i + 2] != (v & 255) || a[4 * i + 3] != 255) return 0; } return 1; }
static void fail(const char *why, int kind, int w, int h, uint64_t got, int64_t x) { atomic_fetch_add(&bad, 1); printf("BAD %s: kind %d %dx%d got %llu info %lld\n", why, kind, w, h, got, x); }
static void *work(void *arg) {
    R r = {seed0 + 0x9e3779b97f4a7c15ull * ((uint64_t)(intptr_t)arg + 1)};
    uint8_t *src = wall(ROOM), *scr = wall(ROOM), *dst = wall(ROOM); uint8_t *back = malloc(N * 4 + 1), *c2 = malloc(ROOM); uint32_t *t = malloc(N * 4); void *aw = malloc(compression_decode_scratch_buffer_size(COMPRESSION_ZLIB));
    struct libdeflate_decompressor *ld = libdeflate_alloc_decompressor();
    while (now() < until) {
        int kind = rnd(3) ? 19 + rnd(3) : rnd(22), w, h, q = rnd(20);
        if (q < 6) w = h = 64; else if (q < 9) w = 512, h = 64; else if (q < 14) w = 64 * (1 + rnd(8)), h = 1 + rnd(64); else if (q < 17) w = 1 + rnd(512), h = 1 + rnd(64); else if (q < 19) w = 1 + rnd(9), h = 1 + rnd(9); else { w = 1 + rnd(2048); h = 1 + rnd(120); if (rnd(2)) { w = 1024; h = 64; } }
        gen(&r, kind, t, w, h);
        size_t n = (size_t)w * h * 4, stride = w * 4 + (rnd(2) ? 0 : rnd(3) ? rnd(300) : 4 * rnd(200)), len = stride * (h - 1) + w * 4;
        if (len > ROOM) { stride = w * 4; len = n; }
        uint8_t *s = rnd(4) ? src + ROOM - len : src + rnd(16) * (len + 16 <= ROOM);
        for (int y = 0; y < h; y++) memcpy(s + y * stride, t + y * w, w * 4);
        size_t sn = rnd(5) ? 3 * n + 8 + (rnd(2) ? rnd(64) : 0) : rnd(2) ? n + rnd(2 * n + 8) : n; uint8_t *z = scr + ROOM - sn;
        memset(z, (int)rnd(256), sn);
        size_t cap = n + 5 * ((n + 65534) / 65535); uint8_t *o = dst + ROOM - cap;
        uint64_t got = pack(s, len, stride, w, h, z, sn, o, cap);
        atomic_fetch_add(&done, 1); atomic_fetch_add(&kinds[kind], 1);
        if (!got || got > cap) { fail("size", kind, w, h, got, trapc ? trapc() : 0); continue; }
        St st = {o, got}; int64_t m = strict(&st, back, n);
        if (m != (int64_t)n || !same(back, t, w * h)) fail("strict", kind, w, h, got, m);
        blocks[0] += st.stored; blocks[1] += st.fixed; blocks[2] += st.dynamic; ones += st.onedist; if (st.maxlit > 14) fail("width", kind, w, h, got, st.maxlit); maxlit14 += st.maxlit == 14; maxcl7 += st.maxcl == 7; far += st.maxdist == 32768;
        size_t an; memset(back, 1, n); int e = libdeflate_deflate_decompress(ld, o, got, back, n, &an); if (e || an != n || !same(back, t, w * h)) fail("libdeflate", kind, w, h, got, e);
        memset(back, 1, n); size_t ap = compression_decode_buffer(back, n + 1, o, got, aw, COMPRESSION_ZLIB); if (ap != n || !same(back, t, w * h)) fail("apple", kind, w, h, got, (int64_t)ap);
        z_stream zs = {.next_in = o, .avail_in = (uInt)got, .next_out = back, .avail_out = (uInt)n + 1}; memset(back, 1, n); inflateInit2(&zs, -15); int ze = inflate(&zs, Z_FINISH); if (ze != Z_STREAM_END || zs.total_out != n || zs.avail_in || !same(back, t, w * h)) fail("zlib", kind, w, h, got, ze); inflateEnd(&zs);
        // exact room gives the same bytes, one less is refused, and so is a random smaller one
        memcpy(c2, o, got); memset(z, (int)rnd(256), sn); uint64_t g2 = pack(s, len, stride, w, h, z, sn, dst + ROOM - got, got); if (g2 != got || memcmp(c2, dst + ROOM - got, got)) fail("tight", kind, w, h, g2, got);
        if (got > 1) { size_t sm = rnd(2) ? got - 1 : 1 + rnd(got - 1); uint64_t g3 = pack(s, len, stride, w, h, z, sn, dst + ROOM - sm, sm); if (g3) fail("no refusal", kind, w, h, g3, sm); if (trapc && trapc()) fail("trap", kind, w, h, g3, trapc()); }
        for (int y = 0; y < h; y++) if (memcmp(s + y * stride, t + y * w, w * 4)) { fail("source changed", kind, w, h, 0, y); break; }
    }
    return NULL;
}
int main(int c, char **v) {
    page = getpagesize(); void *l = dlopen(v[1], RTLD_NOW); if (!l) { puts(dlerror()); return 2; } pack = (Pack)dlsym(l, "sm_pack"); trapc = (int (*)(void))dlsym(l, "blood_last_trap_code");
    static const char *f[] = {"apps@1.1920x1008", "apps@2.3840x2016", "article@1.1920x1008", "article@2.3840x2016", "code@1.1920x1008", "code@2.3840x2016", "photo@1.1920x1008", "sheet@1.1920x1008", "sheet@2.3840x2016"};
    for (int i = 0; i < 9; i++) { char p[256]; snprintf(p, 256, "corpus/%s.bgra", f[i]); sscanf(strstr(f[i], ".") + 1, "%dx%d", &cw[nc], &ch[nc]); FILE *in = fopen(p, "rb"); if (!in) continue; corpus[nc] = malloc(4ull * cw[nc] * ch[nc]); fread(corpus[nc], 4, (size_t)cw[nc] * ch[nc], in); fclose(in); nc++; }
    until = now() + atof(v[2]); int T = atoi(v[3]); seed0 = c > 5 ? strtoull(v[5], 0, 0) : 12345; pthread_attr_t a; pthread_attr_init(&a); pthread_attr_setstacksize(&a, atoi(v[4]) << 10); pthread_t th[64]; for (int i = 0; i < T; i++) pthread_create(&th[i], &a, work, (void *)(intptr_t)i); for (int i = 0; i < T; i++) pthread_join(th[i], 0);
    printf("%ld tiles, %ld bad. blocks stored %ld fixed %ld dynamic %ld; one-distance trees %ld, 14-bit trees %ld, 7-bit headers %ld, distance 32768 seen %ld\n", done, bad, blocks[0], blocks[1], blocks[2], ones, maxlit14, maxcl7, far); for (int i = 0; i < 22; i++) printf("k%d:%ld ", i, kinds[i]); puts(""); return bad != 0;
}
