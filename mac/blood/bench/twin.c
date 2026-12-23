// C translation of tiles, for the same little-endian arm64 host.
#include <arm_neon.h>
#include <stdint.h>
#include <string.h>

typedef uint8_t u8;
typedef uint16_t u16;
typedef uint32_t u32;
typedef uint64_t u64;

static inline u32 rd32(const u8 *s) { u32 x; memcpy(&x, s, 4); return x; }
static inline u64 rd64(const u8 *s) { u64 x; memcpy(&x, s, 8); return x; }
static inline void wr64(u8 *s, u64 x) { memcpy(s, &x, 8); }

static void convert(const u8 *restrict src, size_t stride, size_t row, size_t h, u8 *restrict dst) {
    const uint8x16_t order = {2,1,0,3,6,5,4,7,10,9,8,11,14,13,12,15};
    const uint8x16_t opaque = vreinterpretq_u8_u32(vdupq_n_u32(0xff000000));
    for (size_t y = 0; y < h; y++) {
        const u8 *s = src + y * stride;
        u8 *d = dst + y * row;
        size_t x = 0;
        #pragma clang loop unroll_count(4)
        for (; x + 16 <= row; x += 16)
            vst1q_u8(d + x, vorrq_u8(vqtbl1q_u8(vld1q_u8(s + x), order), opaque));
        for (; x < row; x += 4) {
            d[x] = s[x+2]; d[x+1] = s[x+1]; d[x+2] = s[x]; d[x+3] = 255;
        }
    }
}

static size_t stored(const u8 *raw, size_t n, u8 *out, size_t cap) {
    if (cap < n + (n + 65534) / 65535 * 5) return 0;
    size_t at = 0;
    while (n) {
        u32 k = n > 65535 ? 65535 : (u32)n;
        out[at] = n == k;
        u32 lengths = k | ((65535 - k) << 16);
        memcpy(out + at + 1, &lengths, 4);
        memcpy(out + at + 5, raw, k);
        at += k + 5; raw += k; n -= k;
    }
    return at;
}

static inline unsigned bucket(u32 v) { return (v >> 9) < 31 ? v >> 9 : 31; }

static void order_leaves(u32 *items, size_t n) {
    size_t offsets[32] = {0}, at = 0;
    u32 tmp[288];
    for (size_t i = 0; i < n; i++) {
        tmp[i] = items[i];
        offsets[bucket(tmp[i])]++;
    }
    for (size_t i = 0; i < 32; i++) {
        size_t count = offsets[i];
        offsets[i] = at; at += count;
    }
    size_t high = offsets[31];
    for (size_t i = 0; i < n; i++) items[offsets[bucket(tmp[i])]++] = tmp[i];
    for (size_t i = high + 1; i < n; i++) {
        u32 v = items[i];
        size_t j = i;
        while (j > high && items[j-1] > v) { items[j] = items[j-1]; j--; }
        items[j] = v;
    }
}

static size_t tree(const u32 *freq, size_t n, u8 *lens, unsigned limit) {
    u32 items[288], parent[576], nodes[288];
    size_t used = 0, end = 0;
    for (size_t i = 0; i < n; i++) if (freq[i]) {
        items[used++] = (freq[i] << 9) | (u32)i;
        end = i + 1;
    }
    if (used < 2) {
        lens[used ? items[0] & 511 : 0] = 1;
        return used ? end : 1;
    }
    order_leaves(items, used);
    for (;;) {
        size_t a = 0, b = 0;
        for (size_t i = 0; i < used - 1; i++) {
            u32 weight = 0;
            for (int j = 0; j < 2; j++) {
                if (a < used && (b == i || (items[a] >> 9) <= nodes[b])) {
                    weight += items[a] >> 9;
                    parent[a++] = (u32)(used + i);
                } else {
                    weight += nodes[b];
                    parent[used + b++] = (u32)(used + i);
                }
            }
            nodes[i] = weight;
        }
        size_t k = 2 * used - 2;
        parent[k] = 0;
        while (k) { k--; parent[k] = parent[parent[k]] + 1; }
        if (parent[0] <= limit) break;
        for (size_t i = 0; i < used; i++)
            items[i] = (((items[i] + 512) >> 10) << 9) | (items[i] & 511);
    }
    for (size_t i = 0; i < used; i++) lens[items[i] & 511] = (u8)parent[i];
    return end;
}

static void canonical(const u8 *lens, size_t n, u32 *table) {
    u32 counts[16] = {0}, next = 0;
    for (size_t i = 0; i < n; i++) counts[lens[i]]++;
    for (size_t i = 1; i < 16; i++) {
        u32 count = counts[i];
        counts[i] = next;
        next = (next + count) << 1;
    }
    for (size_t i = 0; i < n; i++) {
        unsigned width = lens[i];
        if (width) {
            u32 bits = __builtin_bitreverse32(counts[width]++) >> (32 - width);
            table[i] = (bits << 8) | width;
        }
    }
}

typedef struct { u32 words[320], freq[19]; size_t n; } Runs;
static inline void add_run(Runs *runs, unsigned sym, unsigned extra, unsigned width) {
    runs->words[runs->n++] = sym | (width << 8) | (extra << 16);
    runs->freq[sym]++;
}

static void describe(Runs *runs, const u8 *lens, size_t length) {
    size_t i = 0;
    while (i < length) {
        size_t start = i;
        unsigned sym = lens[i++];
        while (i < length && lens[i] == sym) i++;
        unsigned n = (unsigned)(i - start);
        if (!sym) {
            while (n >= 11) {
                unsigned count = n > 138 ? 138 : n;
                add_run(runs, 18, count - 11, 7);
                n -= count;
            }
            if (n >= 3) { add_run(runs, 17, n - 3, 3); n = 0; }
        } else {
            add_run(runs, sym, 0, 0); n--;
            while (n >= 3) {
                unsigned count = n > 6 ? 6 : n;
                add_run(runs, 16, count - 3, 2);
                n -= count;
            }
        }
        for (; n; n--) add_run(runs, sym, 0, 0);
    }
}

typedef struct { u64 tail, count, pos; } Writer;

static inline __attribute__((always_inline)) void put(Writer *wr, u8 *dst, size_t cap, u64 value, unsigned width) {
    u64 bits = wr->tail | (value << wr->count);
    unsigned n = wr->count + width;
    size_t pos = wr->pos;
    if (pos + 8 <= cap) wr64(dst + pos, bits);
    else for (size_t i = pos; i < cap; i++) dst[i] = bits >> ((i - pos) * 8);
    wr->tail = bits >> (n & 56);
    wr->count = n & 7;
    wr->pos = pos + (n >> 3);
}

static void header(Writer *wr, u8 *dst, size_t cap, const u8 *lens, size_t nl, size_t nd) {
    Runs runs = {0};
    describe(&runs, lens, nl);
    describe(&runs, lens + 288, nd);
    u8 widths[19] = {0};
    u32 table[19];
    tree(runs.freq, 19, widths, 7);
    canonical(widths, 19, table);
    const u8 order[19] = {16,17,18,0,8,7,9,6,10,5,11,4,12,3,13,2,14,1,15};
    size_t nc = 19;
    while (nc > 4 && !widths[order[nc-1]]) nc--;
    put(wr, dst, cap, 5 | ((nl - 257) << 3) | ((nd - 1) << 8) | ((nc - 4) << 13), 17);
    for (size_t i = 0; i < nc; i++) put(wr, dst, cap, widths[order[i]], 3);
    for (size_t i = 0; i < runs.n; i++) {
        u64 run = runs.words[i], c = table[run & 255];
        unsigned n = c & 255;
        put(wr, dst, cap, (c >> 8) | ((run >> 16) << n), n + ((run >> 8) & 255));
    }
}

static inline size_t cost(const u32 *freq, const u8 *lens) {
    size_t bits = 0;
    for (size_t i = 0; i < 318; i++) bits += freq[i] * lens[i];
    return bits;
}

static size_t emit(const u8 *buf, size_t n, size_t end, const u32 *freq, size_t extra, u8 *dst, size_t cap) {
    u8 lens[320] = {0};
    size_t nl = tree(freq, 286, lens, 14);
    size_t nd = tree(freq + 288, 30, lens + 288, 14);
    Writer wr = {0};
    header(&wr, dst, cap, lens, nl, nd);
    size_t bits = wr.pos * 8 + wr.count + cost(freq, lens) + extra;
    if (bits < 4096) {
        u8 fixed[320];
        memset(fixed, 8, 320); memset(fixed + 144, 9, 112);
        memset(fixed + 256, 7, 24); memset(fixed + 288, 5, 32);
        size_t small = 3 + cost(freq, fixed) + extra;
        if (small <= bits) {
            bits = small; wr = (Writer){0};
            put(&wr, dst, cap, 3, 3);
            memcpy(lens, fixed, 320);
        }
    }
    size_t size = (bits + 7) >> 3;
    if (size >= n + 5 * ((n + 65534) / 65535)) return stored(buf, n, dst, cap);
    if (size > cap) return 0;
    u32 table[320];
    canonical(lens, 288, table);
    canonical(lens + 288, 32, table + 288);
    size_t pos = 0, t = n + 8;
    while (pos < n) {
        u64 token = t < end ? rd64(buf + t) : n - pos;
        size_t stop = pos + (token & 0xfffff);
        while (pos + 4 <= stop) {
            u32 pixel = rd32(buf + pos);
            u64 a = table[pixel & 255], b = table[(pixel >> 8) & 255];
            u64 c = table[(pixel >> 16) & 255], d = table[pixel >> 24];
            u64 lo = (a >> 8) | ((b >> 8) << (a & 255));
            u64 hi = (c >> 8) | ((d >> 8) << (c & 255));
            put(&wr, dst, cap, lo | (hi << ((a + b) & 255)), (a + b + c + d) & 255);
            pos += 4;
        }
        while (pos < stop) {
            u32 c = table[buf[pos++]];
            put(&wr, dst, cap, c >> 8, c & 255);
        }
        if (t == end) break;
        unsigned lc = (token >> 29) & 31, dc = (token >> 34) & 31;
        u64 l = table[257 + lc], d = table[288 + dc];
        unsigned la = lc < 8 || lc == 28 ? 0 : (lc >> 2) - 1;
        unsigned da = dc < 4 ? 0 : (dc >> 1) - 1;
        u64 left = (l >> 8) | (((token >> 39) & 31) << (l & 255));
        u64 right = (d >> 8) | ((token >> 44) << (d & 255));
        put(&wr, dst, cap, left | (right << ((l & 255) + la)), ((l + d) & 255) + la + da);
        pos += (token >> 20) & 511;
        t += 8;
    }
    put(&wr, dst, cap, table[256] >> 8, table[256] & 255);
    return size;
}

static inline size_t prefix(const u8 *a, const u8 *b, size_t n) {
    size_t i = 0;
    for (; i + 64 <= n; i += 64) {
        uint8x16_t x0 = veorq_u8(vld1q_u8(a+i), vld1q_u8(b+i));
        uint8x16_t x1 = veorq_u8(vld1q_u8(a+i+16), vld1q_u8(b+i+16));
        uint8x16_t x2 = veorq_u8(vld1q_u8(a+i+32), vld1q_u8(b+i+32));
        uint8x16_t x3 = veorq_u8(vld1q_u8(a+i+48), vld1q_u8(b+i+48));
        if (vmaxvq_u8(vorrq_u8(vorrq_u8(x0, x1), vorrq_u8(x2, x3)))) break;
    }
    for (; i + 8 <= n; i += 8) {
        u64 diff = rd64(a + i) ^ rd64(b + i);
        if (diff) return i + (__builtin_ctzll(diff) >> 3);
    }
    while (i < n && a[i] == b[i]) i++;
    return i;
}

static inline size_t extend(const u8 *s, size_t pos, size_t ref, size_t n) {
    u64 diff = rd64(s + pos + 4) ^ rd64(s + ref + 4);
    if (diff) return 4 + ((__builtin_ctzll(diff) >> 5) << 2);
    if (pos + 12 >= n) return n - pos;
    return 12 + (prefix(s + pos + 12, s + ref + 12, n - pos - 12) & ~(size_t)3);
}

static inline size_t hash(u64 v, unsigned shift) { return (v * 0x9e3779b97f4a7c15ULL) >> shift; }

typedef struct { size_t at, start, last, extra; } Tokens;

static inline __attribute__((always_inline)) void copy(Tokens *tk, u8 *buf, u32 *freq, size_t p, size_t len, size_t dist) {
    u64 d = dist - 1, da = 62 - __builtin_clzll(d);
    u64 dc = (da << 1) + (d >> da), de = d & ((1ULL << da) - 1);
    u64 x = len - 3, la = x < 8 || len == 258 ? 0 : 61 - __builtin_clzll(x);
    u64 lc = len == 258 ? 28 : (la << 2) + (x >> la), le = x & ((1ULL << la) - 1);
    freq[257+lc]++; freq[288+dc]++; tk->extra += la + da;
    wr64(buf + tk->at, (p - tk->start) | (len << 20) | (lc << 29) | (dc << 34) | (le << 39) | (de << 44));
    tk->at += 8; tk->start = p + len; tk->last = dist;
}

// No pixel matches at p. Let the last copy run into it, then try bytes that
// repeat the pixel on the left. Returns the next pixel to look at.
static __attribute__((noinline)) size_t partial(Tokens *tk, u8 *buf, u32 *freq, u16 *pairs, u16 *one,
                                                unsigned ps, unsigned os, size_t p, size_t n) {
    size_t from = p;
    if (p == tk->start) {
        u32 diff = rd32(buf + p) ^ rd32(buf + p - tk->last);
        size_t r = __builtin_ctz(diff | 0xff000000) >> 3;
        u64 old = rd64(buf + tk->at - 8);
        size_t len = (old >> 20) & 511;
        if (r && len + r < 258) {
            unsigned lc = (old >> 29) & 31, dc = (old >> 34) & 31;
            freq[257+lc]--; freq[288+dc]--;
            tk->extra -= (lc < 8 ? 0 : (lc >> 2) - 1) + (dc < 4 ? 0 : (dc >> 1) - 1);
            tk->at -= 8;
            tk->start = p - len - (old & 0xfffff);
            copy(tk, buf, freq, p - len, len + r, tk->last);
            from = p + r;
        }
    }
    size_t next = p + 4;
    if (p + 8 <= n) {
        u64 diff = rd64(buf + p) ^ rd64(buf + p - 4);
        size_t s = (u32)diff ? next - (__builtin_clz((u32)diff) >> 3) : p;
        if (s < from) s = from;
        size_t e = next + (__builtin_ctzll((diff >> 32) | (1ULL << 32)) >> 3);
        if (e >= s + 3) {
            if (e == p + 8) {
                size_t stop = n - e > 240 ? e + 240 : n;
                e += prefix(buf + e, buf + e - 4, stop - e);
            }
            for (size_t i = from; i < s; i++) freq[buf[i]]++;
            copy(tk, buf, freq, s, e - s, 4);
            for (; next < e; next += 4) {
                u64 v = rd64(buf + next);
                pairs[hash(v, ps)] = next >> 2;
                one[hash((u32)v, os)] = next >> 2;
            }
            from = e;
        }
    }
    for (size_t i = from; i < next; i++) freq[buf[i]]++;
    return next;
}

static inline __attribute__((always_inline)) size_t scan(u8 *restrict buf, size_t n, size_t row, u8 *restrict dst, size_t cap,
        u16 *restrict pairs, u16 *restrict links, u16 *restrict one, unsigned ps, unsigned os, size_t mask) {
    int dense = 0;
    if (n >= 1024) {
        size_t step = ((n >> 6) & ~(size_t)3) - 4, same = 0;
        for (size_t i = 0; i < 64; i++) {
            u64 v = rd64(buf + i * step);
            same += (u32)(v >> 32) == (u32)v;
        }
        dense = same < 26;
    }
    u32 freq[320] = {0};
    Tokens tk = {.at = n + 8, .last = 4};
    size_t p = 0;
    wr64(buf + n, 0);
    while (p < n) {
        u64 pair = rd64(buf + p);
        u32 pixel = pair;
        size_t k = hash(pair, ps), key = hash(pixel, os);
        size_t ref = pairs[k] * 4, prev = one[key] * 4;
        size_t dist = 0, size = 0;
        one[key] = p >> 2;
        if (dense) {
            pairs[k] = p >> 2;
            if (p > ref && p - ref <= 32768 && rd64(buf + ref) == pair) {
                dist = p - ref;
                size = extend(buf, p, ref, n);
            } else if (p > prev && p - prev <= 32768 && rd32(buf + prev) == pixel) {
                dist = p - prev;
                size = extend(buf, p, prev, n);
            }
        } else {
            links[(p >> 2) & mask] = pairs[k];
            pairs[k] = p >> 2;
            if (p >= 4 && rd32(buf + p - 4) == pixel) {
                dist = 4;
                size = extend(buf, p, p - 4, n);
            }
            if (p >= row && rd32(buf + p - row) == pixel) {
                size_t above = extend(buf, p, p - row, n);
                if (above > size) { dist = row; size = above; }
            }
            for (unsigned depth = 0; p > ref && p - ref <= 32768 && depth < 12; depth++) {
                if (rd64(buf + ref) != pair || size >= 128) break;
                if (p - ref != 4 && p - ref != row && rd32(buf+p+size) == rd32(buf+ref+size)) {
                    size_t candidate = extend(buf, p, ref, n);
                    if (candidate > size) { dist = p - ref; size = candidate; }
                }
                if (size >= 128) break;
                size_t next = links[(ref >> 2) & mask] * 4;
                if (next >= ref) break;
                ref = next;
            }
            if ((!size || (size == 4 && p - prev < dist)) && p > prev &&
                p - prev <= 32768 && rd32(buf + prev) == pixel) {
                dist = p - prev;
                size = 4;
            }
        }
        if (!size) {
            if (dense && p) { p = partial(&tk, buf, freq, pairs, one, ps, os, p, n); continue; }
            freq[pixel & 255]++; freq[(pixel >> 8) & 255]++; freq[(pixel >> 16) & 255]++; freq[255]++;
            p += 4;
            continue;
        }
        if (size >= 8) {
            size_t last = p + size - 4;
            for (size_t j = size > 96 ? last : p + 4; j <= last; j += 4) {
                u64 v = rd64(buf + j);
                size_t k2 = hash(v, ps);
                links[(j >> 2) & mask] = pairs[k2];
                pairs[k2] = j >> 2;
                one[hash((u32)v, os)] = j >> 2;
            }
        }
        while (p > tk.start && p > dist && buf[p-1] == buf[p-dist-1]) {
            p--; size++; freq[buf[p]]--;
        }
        while (size) {
            size_t len = size <= 258 ? size : (size < 261 ? size - 3 : 258);
            size_t actual = dist;
            if (dist > 4 && len >= 32 && p >= 4 && rd32(buf+p) == rd32(buf+p-4) &&
                !memcmp(buf+p, buf+p-4, len)) actual = 4;
            copy(&tk, buf, freq, p, len, actual);
            size -= len; p += len;
        }
    }
    freq[256] = 1;
    return emit(buf, n, tk.at, freq, tk.extra, dst, cap);
}

static __attribute__((noinline)) size_t parse_small(u8 *buf, size_t n, size_t row, u8 *dst, size_t cap) {
    u16 pairs[4096] = {0}, links[4096] = {0}, one[4096] = {0};
    return scan(buf, n, row, dst, cap, pairs, links, one, 52, 52, 4095);
}

static __attribute__((noinline)) size_t parse_wide(u8 *buf, size_t n, size_t row, u8 *dst, size_t cap) {
    u16 pairs[8192] = {0}, links[8192] = {0}, one[16384] = {0};
    return scan(buf, n, row, dst, cap, pairs, links, one, 51, 50, 8191);
}

static size_t parse(u8 *buf, size_t n, size_t row, u8 *dst, size_t cap) {
    return n <= 16384 ? parse_small(buf, n, row, dst, cap) : parse_wide(buf, n, row, dst, cap);
}

static inline int overlap(const void *a, size_t n, const void *b, size_t m) {
    uintptr_t x = (uintptr_t)a, y = (uintptr_t)b;
    return x <= y ? y - x < n : x - y < m;
}

uint64_t sm_pack(const uint8_t *restrict src, size_t len, uint64_t stride, uint64_t w, uint64_t h,
                 uint8_t *restrict scratch, size_t sn, uint8_t *restrict out, size_t cap) {
    if (!src || !scratch || !out || !w || !h || w > 2048 || h > 120) return 0;
    size_t row = w * 4, n = row * h;
    if (stride < row || len < row || sn < n || !cap) return 0;
    if (h > 1 && stride > (len - row) / (h - 1)) return 0;
    if (overlap(src, len, scratch, sn) || overlap(src, len, out, cap) ||
        overlap(scratch, sn, out, cap)) return 0;
    convert(src, stride, row, h, scratch);
    if (n > 262144 || sn < 3 * n + 8) return stored(scratch, n, out, cap);
    return parse(scratch, n, row, out, cap);
}
