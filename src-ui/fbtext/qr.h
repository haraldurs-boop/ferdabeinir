/* Minimal QR Code encoder: byte mode, error correction level M, versions 1-6 (up to 106 bytes).
 * Written for fbtext (no dependencies). Follows ISO/IEC 18004: Reed-Solomon over GF(256)/0x11D,
 * block interleaving, function patterns, zig-zag data placement, 8 masks with penalty scoring,
 * BCH-coded format information. */
#include <stdint.h>
#include <string.h>

#define QR_MAX 41                       /* version 6: 17 + 4*6 */
static uint8_t qr_mod[QR_MAX][QR_MAX], qr_fn[QR_MAX][QR_MAX];
static int qr_size;

/* level M tables, index = version */
static const int QR_TOTAL[7]  = {0, 26, 44, 70, 100, 134, 172};   /* total codewords */
static const int QR_ECB[7]    = {0, 10, 16, 26, 18, 24, 16};      /* EC codewords per block */
static const int QR_BLOCKS[7] = {0, 1, 1, 1, 2, 2, 4};
static const int QR_ALIGN[7]  = {0, 0, 18, 22, 26, 30, 34};       /* second alignment coordinate (first is 6) */

static uint8_t gf_exp[512], gf_log[256];
static void gf_init(void) {
    int x = 1;
    for (int i = 0; i < 255; i++) { gf_exp[i] = (uint8_t)x; gf_log[x] = (uint8_t)i; x <<= 1; if (x & 0x100) x ^= 0x11D; }
    for (int i = 255; i < 512; i++) gf_exp[i] = gf_exp[i - 255];
}
static uint8_t gf_mul(uint8_t a, uint8_t b) { return (a && b) ? gf_exp[gf_log[a] + gf_log[b]] : 0; }

static void rs_ec(const uint8_t *data, int dlen, int n, uint8_t *ec) {
    uint8_t g[32]; memset(g, 0, sizeof g); g[0] = 1;            /* g[0] = highest-degree coefficient */
    for (int i = 0; i < n; i++)
        for (int j = i + 1; j > 0; j--) g[j] ^= gf_mul(g[j - 1], gf_exp[i]);
    memset(ec, 0, n);
    for (int i = 0; i < dlen; i++) {
        uint8_t f = data[i] ^ ec[0];
        memmove(ec, ec + 1, n - 1); ec[n - 1] = 0;
        for (int k = 0; k < n; k++) ec[k] ^= gf_mul(g[k + 1], f);
    }
}

static void qr_set(int x, int y, int dark) { qr_mod[y][x] = (uint8_t)dark; qr_fn[y][x] = 1; }

static void qr_finder(int cx, int cy) {             /* 7x7 finder with 1-module separator */
    for (int dy = -1; dy <= 7; dy++) for (int dx = -1; dx <= 7; dx++) {
        int x = cx + dx, y = cy + dy;
        if (x < 0 || y < 0 || x >= qr_size || y >= qr_size) continue;
        int in = dx >= 0 && dx <= 6 && dy >= 0 && dy <= 6;
        int dark = in && (dx == 0 || dx == 6 || dy == 0 || dy == 6 || (dx >= 2 && dx <= 4 && dy >= 2 && dy <= 4));
        qr_set(x, y, dark);
    }
}

static int qr_mask_bit(int m, int x, int y) {
    switch (m) {
        case 0: return (x + y) % 2 == 0;
        case 1: return y % 2 == 0;
        case 2: return x % 3 == 0;
        case 3: return (x + y) % 3 == 0;
        case 4: return (x / 3 + y / 2) % 2 == 0;
        case 5: return x * y % 2 + x * y % 3 == 0;
        case 6: return (x * y % 2 + x * y % 3) % 2 == 0;
        default: return ((x + y) % 2 + x * y % 3) % 2 == 0;
    }
}

static void qr_format(int mask) {
    int data = (0 << 3) | mask;                     /* level M = 00 */
    int rem = data;
    for (int i = 0; i < 10; i++) rem = (rem << 1) ^ ((rem >> 9) * 0x537);
    int bits = ((data << 10) | rem) ^ 0x5412;
#define B(i) ((bits >> (i)) & 1)
    for (int i = 0; i <= 5; i++) qr_set(8, i, B(i));
    qr_set(8, 7, B(6)); qr_set(8, 8, B(7)); qr_set(7, 8, B(8));
    for (int i = 9; i < 15; i++) qr_set(14 - i, 8, B(i));
    for (int i = 0; i < 8; i++) qr_set(qr_size - 1 - i, 8, B(i));
    for (int i = 8; i < 15; i++) qr_set(8, qr_size - 15 + i, B(i));
    qr_set(8, qr_size - 8, 1);                      /* dark module */
#undef B
}

static int qr_penalty(void) {
    int p = 0, n = qr_size, dark = 0;
    for (int pass = 0; pass < 2; pass++)            /* rule 1: runs of 5+ in rows (pass 0) and columns (pass 1) */
        for (int a = 0; a < n; a++) {
            int run = 1;
            for (int b = 1; b <= n; b++) {
                int same = b < n && (pass ? qr_mod[b][a] == qr_mod[b - 1][a] : qr_mod[a][b] == qr_mod[a][b - 1]);
                if (same) run++; else { if (run >= 5) p += run - 2; run = 1; }
            }
        }
    for (int y = 0; y + 1 < n; y++) for (int x = 0; x + 1 < n; x++) {   /* rule 2: 2x2 blocks */
        int c = qr_mod[y][x];
        if (qr_mod[y][x + 1] == c && qr_mod[y + 1][x] == c && qr_mod[y + 1][x + 1] == c) p += 3;
    }
    static const uint8_t pat1[11] = {1,0,1,1,1,0,1,0,0,0,0}, pat2[11] = {0,0,0,0,1,0,1,1,1,0,1};
    for (int a = 0; a < n; a++) for (int b = 0; b + 11 <= n; b++) {     /* rule 3: finder-like patterns */
        int r1 = 1, r2 = 1, c1 = 1, c2 = 1;
        for (int k = 0; k < 11; k++) {
            if (qr_mod[a][b + k] != pat1[k]) r1 = 0;
            if (qr_mod[a][b + k] != pat2[k]) r2 = 0;
            if (qr_mod[b + k][a] != pat1[k]) c1 = 0;
            if (qr_mod[b + k][a] != pat2[k]) c2 = 0;
        }
        p += 40 * (r1 + r2 + c1 + c2);
    }
    for (int y = 0; y < n; y++) for (int x = 0; x < n; x++) dark += qr_mod[y][x];
    int k = (abs(dark * 20 - n * n * 10) + n * n - 1) / (n * n) - 1; /* rule 4: dark balance */
    if (k > 0) p += k * 10;
    return p;
}

/* Encode bytes; returns the side length (21..41), or 0 if too long. Result in qr_mod[y][x] (1 = dark). */
static int qr_encode(const uint8_t *msg, int len) {
    int ver = 0;
    for (int v = 1; v <= 6; v++) {
        int dcw = QR_TOTAL[v] - QR_ECB[v] * QR_BLOCKS[v];
        if (4 + 8 + 8 * len <= dcw * 8) { ver = v; break; }
    }
    if (!ver) return 0;
    gf_init();
    int nb = QR_BLOCKS[ver], ecn = QR_ECB[ver], dtot = QR_TOTAL[ver] - ecn * nb, dper = dtot / nb;

    /* data codewords: mode 0100, 8-bit count, bytes, terminator, pad to byte, pad codewords */
    uint8_t dat[128]; memset(dat, 0, sizeof dat);
    int bit = 0;
#define PUT(val, nbits) do { for (int i_ = (nbits) - 1; i_ >= 0; i_--) { if (((val) >> i_) & 1) dat[bit >> 3] |= (uint8_t)(0x80 >> (bit & 7)); bit++; } } while (0)
    PUT(4, 4); PUT(len, 8);
    for (int i = 0; i < len; i++) PUT(msg[i], 8);
    int term = dtot * 8 - bit; if (term > 4) term = 4;
    bit += term;
    bit = (bit + 7) & ~7;
    for (int i = bit / 8, pad = 0xEC; i < dtot; i++, pad ^= 0xEC ^ 0x11) dat[i] = (uint8_t)pad;
#undef PUT

    /* error correction per block, then interleave */
    uint8_t ec[4][32], all[200]; int na = 0;
    for (int b = 0; b < nb; b++) rs_ec(dat + b * dper, dper, ecn, ec[b]);
    for (int i = 0; i < dper; i++) for (int b = 0; b < nb; b++) all[na++] = dat[b * dper + i];
    for (int i = 0; i < ecn; i++) for (int b = 0; b < nb; b++) all[na++] = ec[b][i];

    /* function patterns */
    qr_size = 17 + 4 * ver;
    memset(qr_mod, 0, sizeof qr_mod); memset(qr_fn, 0, sizeof qr_fn);
    qr_finder(0, 0); qr_finder(qr_size - 7, 0); qr_finder(0, qr_size - 7);
    for (int i = 8; i < qr_size - 8; i++) { qr_set(6, i, i % 2 == 0); qr_set(i, 6, i % 2 == 0); }
    if (ver >= 2) {
        int c = QR_ALIGN[ver];
        for (int dy = -2; dy <= 2; dy++) for (int dx = -2; dx <= 2; dx++) {
            int m = abs(dx) > abs(dy) ? abs(dx) : abs(dy);
            qr_set(c + dx, c + dy, m != 1);
        }
    }
    qr_format(0);                                    /* reserve format areas */

    /* zig-zag data placement (remainder bits stay light) */
    int i = 0, total = na * 8;
    for (int right = qr_size - 1; right >= 1; right -= 2) {
        if (right == 6) right = 5;
        for (int vert = 0; vert < qr_size; vert++)
            for (int j = 0; j < 2; j++) {
                int x = right - j, up = ((right + 1) & 2) == 0;
                int y = up ? qr_size - 1 - vert : vert;
                if (!qr_fn[y][x] && i < total) { qr_mod[y][x] = (all[i >> 3] >> (7 - (i & 7))) & 1; i++; }
            }
    }

    /* choose the mask with the lowest penalty */
    int best = 0, bestp = 1 << 30;
    for (int m = 0; m < 8; m++) {
        for (int y = 0; y < qr_size; y++) for (int x = 0; x < qr_size; x++) if (!qr_fn[y][x] && qr_mask_bit(m, x, y)) qr_mod[y][x] ^= 1;
        qr_format(m);
        int p = qr_penalty();
        if (p < bestp) { bestp = p; best = m; }
        for (int y = 0; y < qr_size; y++) for (int x = 0; x < qr_size; x++) if (!qr_fn[y][x] && qr_mask_bit(m, x, y)) qr_mod[y][x] ^= 1;
    }
    for (int y = 0; y < qr_size; y++) for (int x = 0; x < qr_size; x++) if (!qr_fn[y][x] && qr_mask_bit(best, x, y)) qr_mod[y][x] ^= 1;
    qr_format(best);
    return qr_size;
}
