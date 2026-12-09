#include <stdio.h>
#include <stdlib.h>
#include "qr.h"
int main(int argc, char **argv) {
    gf_init();
    uint8_t d[16] = {32,91,11,120,209,114,220,77,67,64,236,17,236,17,236,17}, ec[10];
    rs_ec(d, 16, 10, ec);
    printf("EC:"); for (int i = 0; i < 10; i++) printf(" %d", ec[i]); printf("   (expect 196 35 39 119 235 215 231 226 93 23)\n");
    int data = 0, rem = 0; rem = data; for (int i = 0; i < 10; i++) rem = (rem << 1) ^ ((rem >> 9) * 0x537);
    int bits = ((data << 10) | rem) ^ 0x5412;
    printf("FMT M0: "); for (int i = 14; i >= 0; i--) putchar('0' + ((bits >> i) & 1)); printf("   (expect 101010000010010)\n");
    if (argc > 1) {
        int n = qr_encode((const uint8_t *)argv[1], (int)strlen(argv[1]));
        FILE *f = fopen("qr.txt", "w");
        for (int y = 0; y < n; y++) { for (int x = 0; x < n; x++) fputc(qr_mod[y][x] ? '1' : '0', f); fputc('\n', f); }
        fclose(f); printf("size %d\n", n);
    }
    return 0;
}
