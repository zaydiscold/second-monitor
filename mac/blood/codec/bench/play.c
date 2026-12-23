// play [-r ROUNDS] [-m MESSAGES_DIR] [-l LIMIT] FILE...
// Plays recorded sequences through the encoder and the decoder, compares every pixel
// of every picture, and prints bytes and processor time per update beside the packer
// used today (tiles.dylib) and Apple's own deflate. Best of the rounds per update.
#include <compression.h>
#include <dlfcn.h>
#include <libproc.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include "../native/codec.h"
typedef uint8_t u8; typedef uint32_t u32; typedef uint16_t u16; typedef uint64_t u64;
typedef u64 (*Pack)(const u8 *, size_t, u64, u64, u64, u8 *, size_t, u8 *, size_t);
static double now(void) { return clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) / 1e6; }
static double work(void) { struct rusage_info_v4 r; proc_pid_rusage(getpid(), RUSAGE_INFO_V4, (rusage_info_t *)&r); return r.ri_instructions / 1e6; }
static int by(const void *a, const void *b) { double x = *(double *)a, y = *(double *)b; return x < y ? -1 : x > y; }
static void *need(size_t n) { void *p = calloc(1, n); if (!p) { puts("out of memory"); exit(2); } return p; }
static void take(void *p, size_t n, FILE *f) { if (fread(p, 1, n, f) != n) { puts("file ends early"); exit(2); } }
enum { CAP = 64 << 20 };
int main(int ac, char **av) {
    int rounds = 1, a = 1, bad = 0; const char *keep = 0; u64 limit = CAP;
    for (; a + 1 < ac && av[a][0] == '-'; a += 2) { if (av[a][1] == 'r') rounds = atoi(av[a + 1]); if (av[a][1] == 'm') keep = av[a + 1]; if (av[a][1] == 'l') limit = strtoull(av[a + 1], 0, 10); }
    const char *lib = getenv("TILES"); void *h = dlopen(lib ? lib : "../../bench/tiles.dylib", RTLD_NOW); Pack pack = h ? (Pack)dlsym(h, "sm_pack") : 0;
    if (!pack) puts("no tiles.dylib: set TILES to compare with the packer");
    printf("%-14s %6s | %8s %8s %8s %8s %6s | %6s %6s %6s | %6s %6s | %6s %6s %6s | %6s %6s %6s | %s\n", "sequence", "tiles", "packer", "apple 1", "ours", "largest", "ratio", "pack", "p95", "max", "apple", "p95", "encode", "p95", "max", "decode", "p95", "max", "first picture; million instructions packer, encode, decode");
    double sum = 0; int files = 0;
    u8 *out = need(CAP), *plain = need(1 << 20), *zip = need(CAP), *scratch = need(compression_encode_scratch_buffer_size(COMPRESSION_ZLIB));
    for (; a < ac; a++) {
        FILE *f = fopen(av[a], "rb"); u32 head[4]; if (!f || fread(head, 4, 4, f) != 4 || memcmp(head, "SMSQ", 4)) { printf("%s: not a sequence\n", av[a]); return 2; }
        int w = head[1], hh = head[2], n = head[3], sw = (w + 63) / 64, sh = (hh + 63) / 64, row = w + 3;
        u32 *cur = need((size_t)w * hh * 4), *pic = need((size_t)row * (hh + 1) * 4), *rects = need(sw * sh * 16), *drawn = need(sw * sh * 16); u8 *sq = need(sw * sh);
        double *t[4], *best[4]; for (int i = 0; i < 4; i++) t[i] = need(n * 8), best[i] = need(n * 8);
        double size[3], first[2] = {0}, most, tiles, did[3] = {0}; char name[64] = {0}; const char *b = strrchr(av[a], '/'); snprintf(name, sizeof name, "%s", b ? b + 1 : av[a]); char *dot = strrchr(name, '.'); if (dot) *dot = 0;
        FILE *m = 0; if (keep) { char path[1024]; snprintf(path, sizeof path, "%s/%s.msgs", keep, name); m = fopen(path, "wb"); if (!m) return 2; fwrite(head, 4, 4, m); }
        for (int q = 0; q < rounds; q++) {
            fseek(f, 16, SEEK_SET); memset(cur, 0, (size_t)w * hh * 4); u64 e = codec_encoder_new(w, hh), d = codec_decoder_new(w, hh); size[0] = size[1] = size[2] = most = tiles = 0;
            for (int i = 0; i < n; i++) {
                u32 k; take(&k, 4, f); memset(sq, 0, sw * sh);
                for (u32 j = 0; j < k; j++) { u16 p[2]; take(p, 4, f); if (p[0] >= sw || p[1] >= sh) return 2; sq[p[1] * sw + p[0]] = 1; int x = p[0] * 64, y = p[1] * 64, ww = w - x < 64 ? w - x : 64; for (int l = y; l < y + 64 && l < hh; l++) take(cur + (size_t)l * w + x, ww * 4, f); }
                int nr = 0; for (int y = 0; y < sh; y++) for (int x = 0; x < sw;) { if (!sq[y * sw + x]) { x++; continue; } int z = x; while (z < sw && z - x < 8 && sq[y * sw + z]) z++; u32 *r = rects + nr++ * 4; r[0] = x * 64; r[1] = y * 64; r[2] = (z * 64 < w ? z * 64 : w) - r[0]; r[3] = hh - y * 64 < 64 ? hh - y * 64 : 64; x = z; }
                double z = 0, z2 = 0, i0 = work(), t0 = now();
                if (pack) for (int j = 0; j < nr; j++) { u32 *r = rects + j * 4; z += 8 + pack((u8 *)(cur + (size_t)r[1] * w + r[0]), ((size_t)w * (r[3] - 1) + r[2]) * 4, w * 4, r[2], r[3], plain, 1 << 20, zip, 1 << 20); }
                double t1 = now(), i1 = work();
                for (int j = 0; j < nr; j++) { u32 *r = rects + j * 4; for (u32 y = 0; y < r[3]; y++) memcpy(plain + y * r[2] * 4, cur + (size_t)(r[1] + y) * w + r[0], r[2] * 4); z2 += 8 + compression_encode_buffer(zip, 1 << 20, plain, r[2] * r[3] * 4, scratch, COMPRESSION_ZLIB); }
                double t2 = now(), i2 = work();
                u64 got = codec_encode(e, (u8 *)cur, (size_t)w * hh * 4, w * 4, rects, nr * 4, limit, out, CAP);
                double t3 = now(), i3 = work();
                if (!got) { if (limit == CAP) { printf("%s: update %d refused\n", name, i); return 1; } z = 0; best[2][i] = t3 - t2; if (!i) { printf("%s: the first picture must fit\n", name); return 1; } continue; }
                int ok = codec_decode(d, out, got, pic, (size_t)row * (hh + 1), drawn, sw * sh * 4); double t4 = now(), i4 = work();
                if (m && !q) { u32 l = got; fwrite(&l, 4, 1, m); fwrite(out, 1, got, m); }
                if (ok < 1 && k) { printf("%s: update %d refused by the decoder\n", name, i); return 1; }
                for (int y = 0; y < hh; y++) for (int x = 0; x < w; x++) { u32 v = cur[(size_t)y * w + x], c = (v >> 16 & 255) | (v & 0xff00) | (v & 255) << 16 | 0xff000000; if (pic[(size_t)(y + 1) * row + 2 + x] != c) { printf("%s: update %d differs at %d,%d: %08x, should be %08x\n", name, i, x, y, pic[(size_t)(y + 1) * row + 2 + x], c); return 1; } }
                if (!i) { first[0] = z; first[1] = got; continue; }
                double v[4] = {t1 - t0, t2 - t1, t3 - t2, t4 - t3}; for (int j = 0; j < 4; j++) if (!q || v[j] < best[j][i]) best[j][i] = v[j];
                did[0] += i1 - i0; did[1] += i3 - i2; did[2] += i4 - i3; size[0] += z; size[1] += z2; size[2] += got; tiles += k; if (got > most) most = got;
            }
            codec_encoder_drop(e); codec_decoder_drop(d);
        }
        int u = n - 1; if (u < 1) u = 1; double c = (double)u * rounds; for (int j = 0; j < 4; j++) qsort(best[j] + 1, u, 8, by);
#define AT(j, p) best[j][1 + (int)((u - 1) * (p))]
        printf("%-14s %6.1f | %8.0f %8.0f %8.0f %8.0f %6.1f | %6.3f %6.3f %6.3f | %6.3f %6.3f | %6.3f %6.3f %6.3f | %6.3f %6.3f %6.3f | %.0f -> %.0f (%.2f); %.1f %.1f %.1f\n", name, tiles / u, size[0] / u, size[1] / u, size[2] / u, most, size[0] / size[2], AT(0, .5), AT(0, .95), AT(0, 1), AT(1, .5), AT(1, .95), AT(2, .5), AT(2, .95), AT(2, 1), AT(3, .5), AT(3, .95), AT(3, 1), first[0], first[1], first[0] / first[1], did[0] / c, did[1] / c, did[2] / c); fflush(stdout);
        if (size[2] > 0 && size[0] > 0) sum += log(size[0] / size[2]), files++;
        if (m) fclose(m); fclose(f); free(cur); free(pic); free(rects); free(drawn); free(sq); for (int i = 0; i < 4; i++) free(t[i]), free(best[i]);
    }
    if (files) printf("geometric mean: %.1f times smaller than the packer\n", exp(sum / files));
    return bad;
}
