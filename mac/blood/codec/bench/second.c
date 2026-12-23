// second [-c] MESSAGES SEQUENCE
// A second decoder, written from FORMAT.md in plain C and sharing no code with core/.
// Reads the messages play -m wrote, rebuilds every picture and compares every pixel with
// the recording. -c also prints how often each choice was made, which is where work goes.
//   cc -O2 -o second bench/second.c
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
typedef uint8_t u8; typedef uint16_t u16; typedef uint32_t u32; typedef uint64_t u64; typedef int64_t i64;
static void die(const char *why) { fprintf(stderr, "%s\n", why); exit(1); }
static const u8 *B; static i64 N; static struct { u32 range, code; i64 pos, back; u64 bits; int held; } c;
static u32 byte(i64 i) { return i >= 0 && i < N ? B[i] : 0; }
static long decisions;
static int bit(u16 *p) {                                   // yes with probability p / 65536
    u32 bound = (c.range >> 16) * *p; int on = c.code < bound; decisions++;
    if (on) c.range = bound, *p += (65504 - *p) >> 5; else c.range -= bound, c.code -= bound, *p -= (*p - 32) >> 5;
    while (c.range < 1u << 24) c.range <<= 8, c.code = c.code << 8 | byte(c.pos++);
    return on;
}
static u32 plain(int n) {                                  // n raw bits, from the back
    while (c.held < n) c.bits |= (u64)byte(N - ++c.back) << c.held, c.held += 8;
    u32 v = c.bits & ((1ull << n) - 1); c.bits >>= n; c.held -= n; return v;
}
#define BLACK 0xff000000u
enum { COPY, NEW, REFINE, PHOTO, REMAP };
static struct { u16 square[4], whole[16], whole_move, copied[8], kind[80], same_move[4], tree[8], more[8], run_all[8], run_len[256], chunk[8], kept[32], first[64], second[64], near[32], cached, gray; } m;
static u32 level[3], levels[24], cache[256], seen[65536], turned[8192];
static int W, H, row, wide, high, across, down, count; static u32 *pic; static u8 *squares, *kinds, *places, *kept; static struct { int x, y; } mv[8];
static struct { long pixel, first, second, near, cached, literal, all, part, runs, photo, chunk, same, px, right; } n;
static void forget(void) {
    for (u16 *p = (u16 *)&m; p < (u16 *)(&m + 1); p++) *p = 32768;
    for (int i = 0; i < 3; i++) level[i] = 256; for (int i = 0; i < 24; i++) levels[i] = 128;
    memset(cache, 0, sizeof cache); memset(seen, 0, sizeof seen); memset(turned, 0, sizeof turned);
}
static u32 slot(u32 x, int bits) { return x * 0x9e3779b1u >> (32 - bits); }
static u32 med(u32 a, u32 b, u32 d) { u32 hi = a > b ? a : b, lo = a > b ? b : a; return d >= hi ? lo : d <= lo ? hi : a + b - d; }
static u32 rice(u32 *s) {
    int k = 0; while (k < 7 && (16u << k) < *s) k++;
    int u = 0; while (u < 12 && !plain(1)) u++;
    u32 f = u < 12 ? (u32)u << k | plain(k) : plain(8);
    *s += f - (*s >> 4); if (!*s) *s = 1;
    return (f & 1 ? 255 - f / 2 : f / 2) & 255;
}
static u32 join(u32 r, u32 g, u32 b) { return (r & 255) | (g & 255) << 8 | (b & 255) << 16 | BLACK; }
#define CH(p, k) ((p) >> (k) & 255)
static u32 literal(u32 w, u32 u, u32 nw) {
    u32 r0 = med(CH(w, 0), CH(u, 0), CH(nw, 0)), g0 = med(CH(w, 8), CH(u, 8), CH(nw, 8)), b0 = med(CH(w, 16), CH(u, 16), CH(nw, 16));
    int gray = bit(&m.gray); u32 g = rice(level + 1); if (gray) return join(r0 + g, g0 + g, b0 + g);
    u32 r = rice(level), b = rice(level + 2); return join(r0 + r + g, g0 + g, b0 + b + g);
}
static u32 gap(u32 a, u32 b) { return a > b ? a - b : b - a; }
static u32 photo(u32 w, u32 u, u32 nw, u32 ne) {
    u32 busy = gap(CH(w, 8), CH(nw, 8)) + gap(CH(u, 8), CH(nw, 8)) + gap(CH(u, 8), CH(ne, 8)); int k = 0; while (busy >> k) k++; if (k > 7) k = 7;
    u32 r0 = med(CH(w, 0), CH(u, 0), CH(nw, 0)), g0 = med(CH(w, 8), CH(u, 8), CH(nw, 8)), b0 = med(CH(w, 16), CH(u, 16), CH(nw, 16));
    u32 g = rice(levels + k * 3 + 1), r = rice(levels + k * 3), b = rice(levels + k * 3 + 2); return join(r0 + r + g, g0 + g, b0 + b + g);
}
static u32 pixel(u32 ww, u32 w, u32 u, u32 nw, u32 ne, u32 no) {
    u64 h = ww * 0xa0761d6478bd642full + u * 0xc2b2ae3d27d4eb4full + nw * 0x165667b19e3779f9ull + ne * 0xd6e8feb86659fd93ull + w * 0x9e3779b97f4a7c15ull;
    u32 *t = seen + (h >> 49) * 2, a = t[0] | BLACK, b = t[1] | BLACK, got; int q = (w == u) | (u == ne) << 1 | (u == nw) << 2 | (w == nw) << 3, s = (t[0] >> 24) * 16 + q; n.pixel++;
    if (a != no && bit(m.first + s)) got = a, n.first++;
    else if (b != no && b != a && bit(m.second + s)) got = b, n.second++;
    else if (w != no && w != a && w != b && bit(m.near + q)) got = w, n.near++;
    else if (u != no && u != a && u != b && u != w && bit(m.near + 16 + q)) got = u, n.near++;
    else if (bit(&m.cached)) got = cache[plain(8)] | BLACK, n.cached++;
    else got = literal(w, u, nw), cache[slot(got, 8)] = got, n.literal++;
    if (got != a) t[1] = t[0] & 0xffffff, t[0] = got & 0xffffff; else if (t[0] >> 24 < 3) t[0] += 1 << 24;
    return got;
}
static int lg(u32 x) { return 31 - __builtin_clz(x); }
static int length(int most) {
    int top = lg(most), at = (top > 7 ? 7 : top) * 32, k = 0; while (k < top && bit(m.run_len + at + k)) k++;
    u32 r = 1; for (int i = k; i--;) r = r * 2 + bit(m.run_len + at + 16 + i); return r - 1;
}
static u32 turn(u32 r) { u32 j = slot(r, 12) * 2; return turned[j] == r ? turned[j + 1] : r; }
static int within(int bx, int by, int k) {
    int r = bx * 8 + 8 < W ? bx * 8 + 8 : W, b = by * 8 + 8 < H ? by * 8 + 8 : H;
    return bx * 8 + mv[k].x >= 0 && by * 8 + mv[k].y >= 0 && r + mv[k].x <= W && b + mv[k].y <= H;
}
static int tree(void) { int i = 1; while (i < 8) i = i * 2 + bit(m.tree + i); return i - 8; }
#define AT(x, y) (((y) + 1) * row + 2 + (x))
#define K(bx, by) (((by) + 1) * (wide + 1) + (bx) + 1)
static void map(void) {
    for (count = 1; count < 8 && bit(m.more + count); count++) mv[count].x = (int)plain(13) - 4096, mv[count].y = (int)plain(13) - 4096;
    for (int sy = 0; sy < down; sy++) for (int sx = 0; sx < across; sx++) {
        int s = (sy + 1) * (across + 1) + sx + 1, l = squares[s - 1], u = squares[s - across - 1]; if (!bit(m.square + (l != 0) + 2 * (u != 0))) continue;
        int x1 = sx * 8 + 8 < wide ? sx * 8 + 8 : wide, y1 = sy * 8 + 8 < high ? sy * 8 + 8 : high, f = K(sx * 8, sy * 8), all = bit(m.whole + l + 3 * u); squares[s] = all ? 1 : 2;
        int v = 0; if (all && count > 1) v = bit(&m.whole_move) ? l ? places[f - 1] : u ? places[f - wide - 1] : 0 : tree(); if (v >= count) die("no such movement");
        for (int by = sy * 8; by < y1; by++) for (int bx = sx * 8; bx < x1; bx++) {
            int i = K(bx, by), lk = kinds[i - 1], uk = kinds[i - wide - 1], k = COPY, p = v;
            if (!all) {
                if (!bit(m.copied + (lk == COPY) + 2 * (uk == COPY) + 4 * (kinds[i - wide - 2] == COPY))) { u16 *t = m.kind + lk * 15 + uk * 3; k = bit(t) ? NEW : bit(t + 1) ? REFINE : bit(t + 2) ? PHOTO : REMAP; }
                p = 0; if (count > 1 && k != NEW && k != PHOTO) { int up = places[i - wide - 1], left = lk == NEW || lk == PHOTO ? up : places[i - 1]; p = bit(m.same_move + (k != COPY) + 2 * (left == up)) ? left : tree(); }
            }
            if (p >= count || (p && !within(bx, by, p))) die("movement from outside"); kinds[i] = k; places[i] = p;
        }
    }
}
// One row of one unbroken run of coded blocks, from block a up to z.
static void stretch(int y, int a, int z) {
    int end = z * 8 < W ? z * 8 : W;
    for (int x = a * 8; x < end;) {
        int b = K(x / 8, y / 8), kind = kinds[b], to = (x | 7) + 1; while (to < end && kinds[K(to / 8, y / 8)] == kind) to += 8; if (to > end) to = end;
        u32 *p = pic + AT(0, y), *u = p - row;
        if (kind == NEW) while (x < to) {
            u32 w = p[x - 1];
            if (w != u[x] || u[x] != u[x - 1] || u[x] != u[x + 1]) { p[x] = pixel(p[x - 2], w, u[x], u[x - 1], u[x + 1], 0); x++; continue; }
            int most = 1; while (most < to - x && u[x + most + 1] == w) most++; int top = lg(most); n.runs += 1;
            if (bit(m.run_all + (top > 7 ? 7 : top))) { n.all++; n.right += most; while (most--) p[x++] = w; continue; }
            int run = length(most); if (run >= most) die("run too long"); n.part++; n.right += run; while (run--) p[x++] = w;
            p[x] = pixel(w, w, w, w, u[x + 1], w); x++;
        } else if (kind == PHOTO) for (; x < to; x++) p[x] = photo(p[x - 1], u[x], u[x - 1], u[x + 1]), n.photo++;
        else while (x < to) {
            int f = x / 8 + 1, e = x + 8 < to ? x + 8 : to, t = kind == REMAP, g = (kept[f] & 1) + (x > a * 8 ? (kept[f - 1] & 1) * 2 : 0); n.chunk++;
            if ((kept[f] = bit(m.chunk + g + 4 * t))) { n.same++; for (; x < e; x++) if (t) p[x] = turn(p[x]); continue; }
            for (int past = 1; x < e; x++) {
                u32 was = p[x], r = t ? turn(was) : was, w = p[x - 1]; int q = (past & 3) | (r == w) * 4 | (r == u[x]) * 8 | (w == u[x] && u[x] == u[x + 1] && u[x] == u[x - 1]) * 16; n.px++;
                if (bit(m.kept + q)) { p[x] = r; past = past * 2 + 1; continue; }
                past *= 2; p[x] = pixel(p[x - 2], w, u[x], u[x - 1], u[x + 1], r); if (t) { u32 j = slot(was, 12) * 2; turned[j] = was; turned[j + 1] = p[x]; }
            }
        }
    }
}
static void decode(const u8 *msg, u32 size, u32 *old) {
    B = msg; N = size; memset(&c, 0, sizeof c); c.range = ~0u; for (int i = 0; i < 4; i++) c.code = c.code << 8 | byte(c.pos++);
    u16 odds = 64; if (bit(&odds)) { if (plain(1)) for (int i = 0; i < row * (H + 1); i++) pic[i] = BLACK; forget(); }
    memset(squares, 0, (across + 1) * (down + 1)); memset(kinds, 0, (wide + 1) * (high + 1)); memset(places, 0, (wide + 1) * (high + 1)); map();
    // Movements one after the other, each from the picture as the one before left it.
    for (int k = 1; k < count; k++) { memcpy(old, pic, 4 * row * (H + 1));
        for (int by = 0; by < high; by++) for (int bx = 0; bx < wide; bx++) if (places[K(bx, by)] == k) for (int y = by * 8; y < by * 8 + 8 && y < H; y++) for (int x = bx * 8; x < bx * 8 + 8 && x < W; x++) pic[AT(x, y)] = old[AT(x + mv[k].x, y + mv[k].y)]; }
    for (int by = 0; by < high; by++) { memset(kept, 0, wide + 1);
        for (int y = by * 8; y < by * 8 + 8 && y < H; y++) for (int a = 0; a < wide;) { if (kinds[K(a, by)] == COPY) { a++; continue; } int z = a; while (z < wide && kinds[K(z, by)] != COPY) z++; stretch(y, a, z); a = z; } }
    if (c.pos + c.back != N + 2 && c.pos + c.back != N + 3) die("the two streams do not meet");
}
int main(int ac, char **av) {
    int tell = ac > 1 && !strcmp(av[1], "-c"); av += tell; if (ac - tell != 3) die("second [-c] MESSAGES SEQUENCE");
    FILE *a = fopen(av[1], "rb"), *b = fopen(av[2], "rb"); u32 ha[4], hb[4]; if (!a || !b || !fread(ha, 16, 1, a) || !fread(hb, 16, 1, b)) die("cannot read"); W = hb[1]; H = hb[2]; if ((int)ha[1] != W || (int)ha[2] != H) die("sizes differ");
    row = W + 3; wide = (W + 7) / 8; high = (H + 7) / 8; across = (W + 63) / 64; down = (H + 63) / 64;
    pic = calloc(row * (H + 1), 4); u32 *old = calloc(row * (H + 1), 4), *want = calloc(W * H, 4); squares = calloc((across + 1) * (down + 1), 1); kinds = calloc((wide + 1) * (high + 1), 1); places = calloc((wide + 1) * (high + 1), 1); kept = calloc(wide + 1, 1);
    long pictures = 0, bytes = 0; u32 size, k;
    while (fread(&k, 4, 1, b) == 1) {
        for (u32 j = 0; j < k; j++) { u16 at[2]; if (!fread(at, 4, 1, b)) die("recording ends early"); int x = at[0] * 64, y = at[1] * 64, w = W - x < 64 ? W - x : 64, h = H - y < 64 ? H - y : 64; for (int l = 0; l < h; l++) if (fread(want + (y + l) * W + x, 4, w, b) != (size_t)w) die("recording ends early"); }
        if (fread(&size, 4, 1, a) != 1) break; u8 *msg = malloc(size + 1); if (fread(msg, 1, size, a) != size) die("messages end early"); if (pictures == 1) memset(&n, 0, sizeof n), decisions = 0;
        decode(msg, size, old); free(msg); bytes += size; pictures++;
        // The recording is B, G, R, anything.
        for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) { u32 v = want[y * W + x], g = CH(v, 16) | (v & 0xff00) | CH(v, 0) << 16 | BLACK; if (g != pic[AT(x, y)]) { printf("%s picture %ld differs at %d,%d\n", av[2], pictures - 1, x, y); return 1; } }
    }
    double d = pictures > 1 ? pictures - 1 : 1; printf("%s: %ld pictures, %ld bytes, every pixel right\n", strrchr(av[2], '/') ? strrchr(av[2], '/') + 1 : av[2], pictures, bytes);
    if (tell) printf("  per update: %.0f decisions; pixels %.0f = first %.0f second %.0f near %.0f table %.0f literal %.0f; flat %.0f = whole %.0f part %.0f, %.0f pixels in them; eights %.0f, right %.0f, single %.0f; photo %.0f\n", decisions / d, n.pixel / d, n.first / d, n.second / d, n.near / d, n.cached / d, n.literal / d, n.runs / d, n.all / d, n.part / d, n.right / d, n.chunk / d, n.same / d, n.px / d, n.photo / d);
}
