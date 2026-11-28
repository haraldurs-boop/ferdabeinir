/*
 * upd-verify: check an Ed25519 signature (RFC 8032, as made by `openssl pkeyutl -sign -rawin`).
 *   upd-verify PUBKEY_HEX FILE SIGFILE     exit 0 = valid, 1 = invalid, 2 = usage/IO error
 * The public key is 64 hex characters; SIGFILE holds the 64-byte raw signature.
 * Uses TweetNaCl (public domain). Files are limited to 1 MB (manifests are tiny; packages are
 * checked by their SHA-256 inside the signed manifest instead).
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "third_party/tweetnacl.h"

void randombytes(unsigned char *x, unsigned long long n) { (void)x; (void)n; abort(); }   /* never used for verify */

#define MAXF (1024 * 1024)

static int hexval(int c) { return c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : c >= 'A' && c <= 'F' ? c - 'A' + 10 : -1; }

static long readall(const char *p, unsigned char *buf, long max)
{
    FILE *f = fopen(p, "rb"); long n;
    if (!f) return -1;
    n = (long)fread(buf, 1, max, f);
    if (fgetc(f) != EOF) n = -1;               /* too big */
    fclose(f);
    return n;
}

int main(int argc, char **argv)
{
    unsigned char pk[32], *sm, *m; unsigned long long mlen; long n, s; int i;
    if (argc != 4 || strlen(argv[1]) != 64) { fprintf(stderr, "usage: upd-verify PUBKEY_HEX FILE SIGFILE\n"); return 2; }
    for (i = 0; i < 32; i++) {
        int a = hexval(argv[1][2 * i]), b = hexval(argv[1][2 * i + 1]);
        if (a < 0 || b < 0) return 2;
        pk[i] = a * 16 + b;
    }
    sm = malloc(64 + MAXF); m = malloc(64 + MAXF);
    if (!sm || !m) return 2;
    s = readall(argv[3], sm, 64);
    if (s != 64) { fprintf(stderr, "bad signature file\n"); return 2; }
    n = readall(argv[2], sm + 64, MAXF);
    if (n < 0) { fprintf(stderr, "cannot read file (or > 1 MB)\n"); return 2; }
    if (crypto_sign_open(m, &mlen, sm, 64 + n, pk) != 0) { printf("INVALID\n"); return 1; }
    printf("OK\n");
    return 0;
}
