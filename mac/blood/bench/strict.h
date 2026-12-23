// A deliberately fussy inflate: refuses everything RFC 1951 lets a decoder refuse.
#include <stdint.h>
#include <string.h>
typedef struct { const uint8_t *p; uint64_t n, bit; int err; int stored, fixed, dynamic, maxlit, maxcl, onedist, nodist; uint32_t maxdist; } St;
static uint32_t gb(St *s, int k) { uint32_t v = 0; for (int i = 0; i < k; i++, s->bit++) { if ((s->bit >> 3) >= s->n) { s->err = 1; return 0; } v |= (uint32_t)((s->p[s->bit >> 3] >> (s->bit & 7)) & 1) << i; } return v; }
typedef struct { uint16_t cnt[16], sym[320]; } Hf;
static int mk(Hf *h, const uint8_t *l, int n) { memset(h->cnt, 0, sizeof h->cnt); for (int i = 0; i < n; i++) h->cnt[l[i]]++; int left = 1; for (int i = 1; i < 16; i++) { left = left * 2 - h->cnt[i]; if (left < 0) return -1; } uint16_t o[16]; o[1] = 0; for (int i = 1; i < 15; i++) o[i + 1] = o[i] + h->cnt[i]; for (int i = 0; i < n; i++) if (l[i]) h->sym[o[l[i]]++] = i; return left; }
static int dc(St *s, Hf *h) { int code = 0, first = 0, idx = 0; for (int i = 1; i < 16; i++) { code |= gb(s, 1); if (s->err) return -1; int c = h->cnt[i]; if (code - c < first) return h->sym[idx + code - first]; idx += c; first = (first + c) << 1; code <<= 1; } s->err = 2; return -1; }
static const uint16_t LB[] = {3,4,5,6,7,8,9,10,11,13,15,17,19,23,27,31,35,43,51,59,67,83,99,115,131,163,195,227,258}, LX[] = {0,0,0,0,0,0,0,0,1,1,1,1,2,2,2,2,3,3,3,3,4,4,4,4,5,5,5,5,0};
static const uint16_t DB[] = {1,2,3,4,5,7,9,13,17,25,33,49,65,97,129,193,257,385,513,769,1025,1537,2049,3073,4097,6145,8193,12289,16385,24577}, DX[] = {0,0,0,0,1,1,2,2,3,3,4,4,5,5,6,6,7,7,8,8,9,9,10,10,11,11,12,12,13,13};
// returns bytes written or -1-reason
static int64_t strict(St *s, uint8_t *o, uint64_t cap) {
    uint64_t at = 0; int last;
    do {
        last = gb(s, 1); int t = gb(s, 2); if (s->err) return -2;
        if (t == 0) { while (s->bit & 7) if (gb(s, 1)) return -3; uint32_t a = gb(s, 16), b = gb(s, 16); if (s->err || (a ^ b) != 65535) return -4; if ((s->bit >> 3) + a > s->n || at + a > cap) return -5; memcpy(o + at, s->p + (s->bit >> 3), a); s->bit += 8ull * a; at += a; s->stored++; continue; }
        Hf L, D; uint8_t l[320];
        if (t == 1) { for (int i = 0; i < 288; i++) l[i] = i < 144 ? 8 : i < 256 ? 9 : i < 280 ? 7 : 8; mk(&L, l, 288); memset(l, 5, 30); mk(&D, l, 30); s->fixed++; }
        else if (t == 2) {
            s->dynamic++; int nl = gb(s, 5) + 257, nd = gb(s, 5) + 1, nc = gb(s, 4) + 4; if (nl > 286 || nd > 30) return -6;
            static const uint8_t ord[19] = {16,17,18,0,8,7,9,6,10,5,11,4,12,3,13,2,14,1,15}; uint8_t c[19] = {0}; for (int i = 0; i < nc; i++) { c[ord[i]] = gb(s, 3); if (c[ord[i]] > s->maxcl) s->maxcl = c[ord[i]]; }
            Hf C; if (mk(&C, c, 19) != 0) return -7; int i = 0;
            while (i < nl + nd) { int y = dc(s, &C); if (y < 0) return -8; if (y < 16) { l[i++] = y; if (y > s->maxlit) s->maxlit = y; continue; } int v = 0, r; if (y == 16) { if (!i) return -9; v = l[i - 1]; r = 3 + gb(s, 2); } else r = y == 17 ? 3 + gb(s, 3) : 11 + gb(s, 7); if (i + r > nl + nd) return -10; while (r--) l[i++] = v; }
            if (!l[256]) return -11; if (mk(&L, l, nl) != 0) return -12;
            int left = mk(&D, l + nl, nd); if (left < 0) return -13; if (left > 0) { int used = 0; for (int k = 0; k < nd; k++) used += !!l[nl + k]; if (used != 1 || D.cnt[1] != 1) return -14; s->onedist++; }
        } else return -15;
        for (;;) { int y = dc(s, &L); if (y < 0) return -16; if (y < 256) { if (at >= cap) return -17; o[at++] = y; continue; } if (y == 256) break; y -= 257; if (y > 28) return -18; uint32_t n = LB[y] + gb(s, LX[y]); if (y == 27 && n == 258) return -19; int d = dc(s, &D); if (d < 0 || d > 29) return -20; uint32_t ds = DB[d] + gb(s, DX[d]); if (s->err || ds > at || ds > 32768) return -21; if (ds > s->maxdist) s->maxdist = ds; if (at + n > cap) return -22; for (; n; n--, at++) o[at] = o[at - ds]; }
    } while (!last);
    while (s->bit & 7) if (gb(s, 1)) return -23;
    return (s->bit >> 3) == s->n ? (int64_t)at : -24;
}
