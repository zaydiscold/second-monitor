// Judges tile packers: BGRA pixels in, raw deflate of R,G,B,255 out.
//   ./judge check  LIB...            random and hostile tiles, guard pages, exact copies only
//   ./judge speed  ROUNDS LIB...     every picture in corpus/, contenders in turn, ABBA
// LIB is a library with sm_pack (tiles.h). "apple" and "libdeflate1/6" are built in.
#include <Accelerate/Accelerate.h>
#include <compression.h>
#include <dirent.h>
#include <dlfcn.h>
#include <libdeflate.h>
#include <libproc.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>
#include <zlib.h>

typedef uint64_t (*Pack)(const uint8_t *src, size_t len, uint64_t stride, uint64_t w, uint64_t h,
                         uint8_t *scratch, size_t scratch_len, uint8_t *out, size_t out_cap);
typedef struct { const char *name; Pack pack; double *ms; uint64_t bytes, ins; } Player;
enum { SCRATCH = 1 << 20, CAP = 1 << 20 };
static uint8_t *scratch, *out, *rgba, *back;

static void swizzle(const uint8_t *s, uint64_t stride, uint64_t w, uint64_t h, uint8_t *d) {
    vImage_Buffer a = {(void *)s, h, w, stride}, b = {d, h, w, w * 4};
    const uint8_t order[4] = {2, 1, 0, 3}, opaque[4] = {0, 0, 0, 255};
    vImagePermuteChannelsWithMaskedInsert_ARGB8888(&a, &b, order, 1, opaque, kvImageDoNotTile);
}
// exactly what the app does today, allocations included
static uint64_t apple(const uint8_t *s, size_t n, uint64_t stride, uint64_t w, uint64_t h, uint8_t *t, size_t tn, uint8_t *o, size_t on) {
    size_t size = w * h * 4, room = size + size / 100 + 256;
    uint8_t *raw = malloc(size), *packed = malloc(room);
    swizzle(s, stride, w, h, raw);
    size_t got = compression_encode_buffer(packed, room, raw, size, NULL, COMPRESSION_ZLIB);
    if (got > on) got = 0;
    memcpy(o, packed, got); free(raw); free(packed);
    return got;
}
static uint64_t ld(int level, const uint8_t *s, uint64_t stride, uint64_t w, uint64_t h, uint8_t *t, uint8_t *o, size_t on) {
    static struct libdeflate_compressor *c[13];
    if (!c[level]) c[level] = libdeflate_alloc_compressor(level);
    swizzle(s, stride, w, h, t);
    return libdeflate_deflate_compress(c[level], t, w * h * 4, o, on);
}
static uint64_t ld1(const uint8_t *s, size_t n, uint64_t st, uint64_t w, uint64_t h, uint8_t *t, size_t tn, uint8_t *o, size_t on) { return ld(1, s, st, w, h, t, o, on); }
static uint64_t ld6(const uint8_t *s, size_t n, uint64_t st, uint64_t w, uint64_t h, uint8_t *t, size_t tn, uint8_t *o, size_t on) { return ld(6, s, st, w, h, t, o, on); }

static Player load(const char *p) {
    if (!strcmp(p, "apple")) return (Player){p, apple};
    if (!strcmp(p, "libdeflate1")) return (Player){p, ld1};
    if (!strcmp(p, "libdeflate6")) return (Player){p, ld6};
    void *h = dlopen(p, RTLD_NOW | RTLD_LOCAL);
    Pack f = h ? (Pack)dlsym(h, "sm_pack") : NULL;
    if (!f) { fprintf(stderr, "%s: %s\n", p, dlerror()); exit(2); }
    const char *slash = strrchr(p, '/');
    return (Player){strdup(slash ? slash + 1 : p), f};
}
static uint64_t len(uint64_t stride, uint64_t w, uint64_t h) { return stride * (h - 1) + w * 4; }

// judged against the plain definition and the system's own zlib, not against any contender
static int right(const uint8_t *s, uint64_t stride, uint64_t w, uint64_t h, const uint8_t *o, uint64_t n) {
    size_t size = w * h * 4;
    z_stream z = {.next_in = (Bytef *)o, .avail_in = (uInt)n, .next_out = back, .avail_out = (uInt)size + 1};
    if (!n || inflateInit2(&z, -15) != Z_OK) return 0;
    int r = inflate(&z, Z_FINISH);
    int ok = r == Z_STREAM_END && z.total_out == size && z.avail_in == 0;
    inflateEnd(&z);
    for (uint64_t y = 0; ok && y < h; y++) for (uint64_t x = 0; x < w; x++) {
        const uint8_t *a = s + y * stride + x * 4, *b = back + (y * w + x) * 4;
        if (a[0] != b[2] || a[1] != b[1] || a[2] != b[0] || b[3] != 255) return 0;
    }
    return ok;
}
static double cpu(void) { return clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) / 1e6; }
static uint64_t instructions(void) {
    struct rusage_info_v4 r; proc_pid_rusage(getpid(), RUSAGE_INFO_V4, (rusage_info_t *)&r); return r.ri_instructions;
}
static uint64_t seed = 88172645463325252ull;
static uint64_t rnd(uint64_t n) { seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17; return seed % n; }

static int check(Player *p, int count) {
    size_t page = getpagesize(), room = 1 << 22;
    // memory that ends at a wall: one byte too far is a crash, not a surprise later
    uint8_t *src = mmap(NULL, room + page, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
    uint8_t *dst = mmap(NULL, room + page, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
    uint8_t *tmp = mmap(NULL, SCRATCH + page, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
    mprotect(src + room, page, PROT_NONE); mprotect(dst + room, page, PROT_NONE); mprotect(tmp + SCRATCH, page, PROT_NONE);
    int bad = 0, small = 0;
    for (int i = 0; i < count && bad < 5; i++) {
        uint64_t w = rnd(4) ? 1 + rnd(512) : 64 * (1 + rnd(8)), h = rnd(4) ? 1 + rnd(64) : 64;
        if (!rnd(40)) { w = 1 + rnd(3); h = 1 + rnd(3); }
        if (!rnd(200)) { w = 1 + rnd(2048); h = 1 + rnd(120); }
        uint64_t stride = w * 4 + (rnd(2) ? 0 : 4 * rnd(300)), n = len(stride, w, h);
        uint8_t *s = src + room - n;
        int kind = (int)rnd(9); uint32_t *q = NULL; uint32_t pal[256]; int colours = 1 + (int)rnd(kind == 3 ? 256 : 6);
        for (int k = 0; k < 256; k++) pal[k] = (uint32_t)rnd(1ull << 32);
        for (uint64_t y = 0; y < h; y++) for (uint64_t x = 0; x < w; x++) {
            uint32_t v = 0; uint8_t *at = s + y * stride + x * 4;
            switch (kind) {
            case 0: v = pal[0]; break;
            case 1: v = (uint32_t)rnd(1ull << 32); break;                        // noise
            case 2: v = pal[rnd(colours)]; break;
            case 3: v = pal[(x / 3 + y) % colours]; break;
            case 4: v = (uint32_t)((x * 255 / w) << 16 | (y * 255 / h) << 8 | ((x + y) & 255)); break;
            case 5: v = pal[(y / 7) % 256]; break;                                // rows
            case 6: v = pal[(x / 5) % 256]; break;                                // columns
            case 7: v = rnd(50) ? pal[0] : (uint32_t)rnd(1ull << 32); break;      // specks
            case 8: v = y && rnd(30) ? *(uint32_t *)(at - stride) : pal[rnd(256)]; break;
            }
            memcpy(at, &v, 4);
        }
        (void)q;
        size_t cap = w * h * 4 + w * h * 4 / 100 + 256;
        memset(tmp, (int)rnd(256), SCRATCH);                                      // must not trust old scratch
        uint8_t *o = dst + room - cap;
        uint64_t got = p->pack(s, n, stride, w, h, tmp, SCRATCH, o, cap);
        if (got > cap || !right(s, stride, w, h, o, got)) {
            printf("  WRONG: tile %d, %llux%llu stride %llu kind %d, %llu bytes\n", i, w, h, stride, kind, got); bad++;
        }
        // too little room must be refused (0), never overrun
        size_t tight = rnd(got ? got : 1); o = dst + room - tight;
        uint64_t t = p->pack(s, n, stride, w, h, tmp, SCRATCH, o, tight);
        if (t && (t > tight || !right(s, stride, w, h, o, t))) { printf("  WRONG with little room: tile %d\n", i); bad++; }
        small += t == 0;
    }
    printf("%-22s %s: %d tiles, %d refused for lack of room\n", p->name, bad ? "FAILED" : "exact", count, small);
    munmap(src, room + page); munmap(dst, room + page); munmap(tmp, SCRATCH + page);
    return bad;
}
static int num(const void *a, const void *b) { double d = *(double *)a - *(double *)b; return (d > 0) - (d < 0); }

int main(int argc, char **argv) {
    int speed = argc > 3 && !strcmp(argv[1], "speed");
    if (!speed && !(argc > 2 && !strcmp(argv[1], "check"))) { fprintf(stderr, "see the top of judge.c\n"); return 2; }
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
    scratch = malloc(SCRATCH); out = malloc(CAP); rgba = malloc(CAP); back = malloc(CAP * 2);
    int first = speed ? 3 : 2, n = argc - first, bad = 0;
    Player *p = calloc(n, sizeof *p);
    for (int i = 0; i < n; i++) p[i] = load(argv[first + i]);
    if (!speed) { for (int i = 0; i < n; i++) { seed = 88172645463325252ull; bad += check(&p[i], 6000); } return bad != 0; }

    int rounds = atoi(argv[2]); if (rounds & 1) rounds++;
    struct dirent **files; int count = scandir("corpus", &files, NULL, alphasort);
    double load3[3]; getloadavg(load3, 3); printf("load %.0f, %d rounds, one thread, CPU time per tile\n", load3[0], rounds);
    for (int shape = 0; shape < 2; shape++) {
        uint64_t tw = shape ? 512 : 64, th = 64;
        printf("\n%llux%llu tiles %s\n%-10s %-20s %9s %9s %9s %10s %9s\n", tw, th, shape ? "(refining, scrolling)" : "(typing)",
               "picture", "packer", "us med", "us p95", "us min", "bytes", "k instr");
        double *all = calloc(n, sizeof *all), *allb = calloc(n, sizeof *allb), *alli = calloc(n, sizeof *alli); int pics = 0;
        for (int f = 0; f < count; f++) {
            char path[512]; int W, H; char *dot = strstr(files[f]->d_name, "."); 
            if (!dot || sscanf(dot, ".%dx%d.bgra", &W, &H) != 2) continue;
            snprintf(path, sizeof path, "corpus/%s", files[f]->d_name);
            FILE *in = fopen(path, "rb"); uint8_t *img = malloc((size_t)W * H * 4);
            if (!in || fread(img, 4, (size_t)W * H, in) != (size_t)W * H) { fprintf(stderr, "bad %s\n", path); return 2; }
            fclose(in);
            uint64_t stride = (uint64_t)W * 4; const uint8_t *tiles[4096]; int t = 0;
            // the same spread of tiles from every picture
            for (uint64_t y = 0; y + th <= (uint64_t)H; y += th) for (uint64_t x = 0; x + tw <= (uint64_t)W; x += tw) tiles[t++] = img + y * stride + x * 4;
            int step = t > 120 ? t / 120 : 1, m = 0; for (int i = 0; i < t && m < 120; i += step) tiles[m++] = tiles[i];
            for (int i = 0; i < n; i++) {
                p[i].bytes = p[i].ins = 0; p[i].ms = calloc(rounds, sizeof(double));
                for (int k = 0; k < m; k++) {
                    uint64_t got = p[i].pack(tiles[k], len(stride, tw, th), stride, tw, th, scratch, SCRATCH, out, CAP);
                    if (!right(tiles[k], stride, tw, th, out, got)) { printf("%s is WRONG on %s tile %d\n", p[i].name, path, k); return 1; }
                    p[i].bytes += got;
                }
            }
            for (int r = 0; r < rounds; r++) for (int j = 0; j < n; j++) {
                int i = r & 1 ? n - 1 - j : j; uint64_t a = instructions(); double from = cpu();
                for (int k = 0; k < m; k++) p[i].pack(tiles[k], len(stride, tw, th), stride, tw, th, scratch, SCRATCH, out, CAP);
                p[i].ms[r] = (cpu() - from) * 1000 / m; p[i].ins += instructions() - a;
            }
            char name[64]; snprintf(name, sizeof name, "%.*s", (int)(dot - files[f]->d_name), files[f]->d_name);
            for (int i = 0; i < n; i++) {
                qsort(p[i].ms, rounds, sizeof(double), num);
                double med = (p[i].ms[rounds / 2] + p[i].ms[rounds / 2 - 1]) / 2, ins = p[i].ins / 1000.0 / rounds / m;
                printf("%-10s %-20s %9.2f %9.2f %9.2f %10.0f %9.1f\n", i ? "" : name, p[i].name, med,
                       p[i].ms[(int)(rounds * 0.95)], p[i].ms[0], (double)p[i].bytes / m, ins);
                all[i] += log(med); allb[i] += log((double)p[i].bytes / m); alli[i] += log(ins); free(p[i].ms);
            }
            pics++; free(img); fflush(stdout);
        }
        printf("over all pictures, against %s (more than 1 is better)\n", p[0].name);
        for (int i = 0; i < n; i++) printf("  %-22s time %5.2fx   size %5.2fx   instructions %5.2fx\n", p[i].name,
            exp((all[0] - all[i]) / pics), exp((allb[0] - allb[i]) / pics), exp((alli[0] - alli[i]) / pics));
    }
    return 0;
}
