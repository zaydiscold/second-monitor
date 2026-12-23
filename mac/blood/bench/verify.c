// Exhaust every corpus tile, including the partial right and bottom edges.
#include "tiles.h"
#include <dirent.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>
#include <zlib.h>

enum { ROOM = 1 << 20, RANDOM = 6000 };
typedef __typeof__(&sm_pack) Pack;
static Pack twin;
static uint8_t *work, *other, *out, *second, *back, *input;
static unsigned count, blocks[3];
#define CHECK(x) do { if (!(x)) { fprintf(stderr, "case %u line %d: %s\n", count, __LINE__, #x); exit(1); } } while (0)

static uint64_t state = 0x91c2da366864eedaULL;
static uint32_t rnd(void) {
    state ^= state << 13; state ^= state >> 7; state ^= state << 17;
    return (uint32_t)state;
}

// Return the upper wall. Both ends of the writable space are guarded.
static uint8_t *wall(void) {
    size_t page = getpagesize();
    uint8_t *s = mmap(NULL, ROOM + 2*page, PROT_NONE, MAP_ANON | MAP_PRIVATE, -1, 0);
    CHECK(s != MAP_FAILED && !mprotect(s + page, ROOM, PROT_READ | PROT_WRITE));
    return s + page + ROOM;
}

static void verify(const uint8_t *src, size_t stride, size_t w, size_t h, int tight) {
    size_t n = 4*w*h, span = stride*(h-1) + 4*w, room = n + 256;
    size_t offset = count % 64, sn = ROOM - offset;
    uint8_t *tmp = work - sn, *tmp2 = other - ROOM + (63-offset);
    uint8_t *a = out - room, *b = second - room;
    if (tight) {
        memset(tmp, rnd(), sn); memset(tmp2, rnd(), ROOM-63+offset);
    }
    size_t got = sm_pack(src, span, stride, w, h, tmp, sn, a, room);
    CHECK(got && got <= room && !blood_last_trap_code());
    size_t want = twin(src, span, stride, w, h, tmp2, ROOM-63+offset, b, room);
    CHECK(want == got && !memcmp(a, b, got));
    z_stream z = {.next_in = a, .avail_in = got, .next_out = back, .avail_out = n+1};
    CHECK(inflateInit2(&z, -15) == Z_OK);
    CHECK(inflate(&z, Z_FINISH) == Z_STREAM_END && z.total_out == n && !z.avail_in);
    CHECK(inflateEnd(&z) == Z_OK);
    for (size_t y = 0; y < h; y++) for (size_t x = 0; x < w; x++) {
        const uint8_t *s = src + y*stride + x*4, *d = back + (y*w + x)*4;
        CHECK(d[0] == s[2] && d[1] == s[1] && d[2] == s[0] && d[3] == 255);
    }
    unsigned block = (a[0] >> 1) & 3;
    CHECK(block < 3); blocks[block]++;
    if (tight) {
        CHECK(sm_pack(src, span, stride, w, h, tmp, sn, out-got, got) == got);
        CHECK(!memcmp(out-got, b, got));
        CHECK(twin(src, span, stride, w, h, tmp2, ROOM-63+offset, second-got, got) == got);
        CHECK(!memcmp(out-got, second-got, got));
        CHECK(!sm_pack(src, span, stride, w, h, tmp, sn, out-got+1, got-1));
        CHECK(!blood_last_trap_code());
        CHECK(!twin(src, span, stride, w, h, tmp2, ROOM-63+offset, second-got+1, got-1));
    }
    count++;
}

static void corpus(void) {
    struct dirent **list;
    int entries = scandir("corpus", &list, NULL, alphasort), pictures = 0;
    CHECK(entries > 0);
    for (int i = 0; i < entries; i++) {
        char path[512], *name = list[i]->d_name, *dot = strchr(name, '.');
        size_t w, h;
        if (dot && sscanf(dot, ".%zux%zu.bgra", &w, &h) == 2) {
            snprintf(path, sizeof path, "corpus/%s", name);
            FILE *f = fopen(path, "rb");
            uint8_t *img = malloc(w*h*4);
            CHECK(f && img && fread(img, 4, w*h, f) == w*h);
            fclose(f);
            unsigned before = count;
            for (size_t tw = 64; tw <= 512; tw *= 8)
                for (size_t y = 0; y < h; y += 64) for (size_t x = 0; x < w; x += tw)
                    verify(img + (y*w+x)*4, w*4, w-x < tw ? w-x : tw, h-y < 64 ? h-y : 64, 0);
            printf("%-28s %u identical\n", name, count-before);
            free(img); pictures++;
        }
        free(list[i]);
    }
    free(list);
    CHECK(pictures == 9);
    printf("all corpus tiles: %u, including partial edges\n", count);
}

static void hostile(void) {
    const unsigned tails[] = {1, 2, 3, 4, 63, 64, 65, 66, 67, 129, 130, 131, 512, 1024};
    for (size_t i = 0; i < sizeof tails/sizeof *tails; i++) {
        size_t w = tails[i], h = w == 1024 ? 64 : 1, n = w*h*4;
        memset(input-n, 255, n);
        verify(input-n, w*4, w, h, 1);
    }
    // Last legal backward distance and the first pixel beyond it.
    for (unsigned period = 8192; period <= 8193; period++) {
        uint8_t *s = input - 131072;
        for (unsigned i = 0; i < 32768; i++) {
            uint32_t pixel = i % period;
            memcpy(s + 4*i, &pixel, 4);
        }
        verify(s, 2048, 512, 64, 1);
    }
    for (unsigned i = 0; i < RANDOM; i++) {
        unsigned w = 1 + rnd()%512, h = 1 + rnd()%64;
        if (i % 89 == 0) { w = 2048; h = 120; }
        if (i % 97 == 0) { w = 1024; h = 64; }
        unsigned stride = w*4 + rnd()%127, span = stride*(h-1) + w*4;
        uint8_t *s = input - span;
        uint32_t pal[257];
        for (unsigned j = 0; j < 257; j++) pal[j] = rnd();
        for (unsigned y = 0; y < h; y++) for (unsigned x = 0; x < w; x++) {
            uint8_t *p = s + y*stride + x*4;
            uint32_t v = rnd();
            switch (i % 8) {
                case 0: break;
                case 1: v = pal[v%3]; break;
                case 2: v = pal[(x/3+y)%257]; break;
                case 3: v = pal[(v & 255) == 0 ? v%257 : 0]; break;
                case 4: v = pal[v%257]; break;
                case 5: if (y && v%33) memcpy(&v, p-stride, 4); break;
                case 6: v = (x + y*3) * 0x010101u; break;
                case 7: v = pal[0]; break;
            }
            memcpy(p, &v, 4); p[3] = rnd();
        }
        verify(s, stride, w, h, 1);
    }
}

static void streams(void) {
    const unsigned shapes[][2] = {{1,1}, {64,64}, {512,64}, {2048,120}};
    uint8_t *src = malloc(ROOM), *tmp = malloc(ROOM), *dst = malloc(ROOM);
    CHECK(src && tmp && dst);
    for (unsigned i = 0; i < 4; i++) {
        uint32_t w = shapes[i][0], h = shapes[i][1], n = w*h*4;
        for (unsigned j = 0; j < n; j++) src[j] = i == 1 ? j & 3 : rnd();
        uint32_t k = sm_pack(src, n, w*4, w, h, tmp, ROOM, dst, ROOM);
        CHECK(k && k <= ROOM && !blood_last_trap_code());
        CHECK(fwrite(&k, 4, 1, stdout) && fwrite(&n, 4, 1, stdout));
        CHECK(fwrite(dst, 1, k, stdout) == k && fwrite(src, 1, n, stdout) == n);
    }
    free(src); free(tmp); free(dst);
}

int main(int argc, char **argv) {
    if (argc == 2 && !strcmp(argv[1], "--streams")) { streams(); return 0; }
    void *lib = dlopen("./twin.dylib", RTLD_NOW | RTLD_LOCAL);
    CHECK(lib && (twin = (Pack)dlsym(lib, "sm_pack")));
    work = wall(); other = wall(); out = wall(); second = wall(); input = wall();
    back = malloc(ROOM); CHECK(back);
    corpus();
    unsigned before = count;
    hostile();
    CHECK(blocks[0] && blocks[1] && blocks[2]);
    printf("%u edge/random cases: exact-fit and one-byte-short at guard pages, scratch offsets 0..63\n", count-before);
    printf("%u total byte-identical + zlib pixel checks (stored %u, fixed %u, dynamic %u)\n",
           count, blocks[0], blocks[1], blocks[2]);
    free(back);
    dlclose(lib);
}
