/* btmon-lite: print L2CAP signalling, BNEP control and HCI disconnects from the HCI monitor channel. */
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>
#include <time.h>
#include <sys/socket.h>

struct sockaddr_hci { sa_family_t f; uint16_t dev, chan; };

int main(void)
{
    struct sockaddr_hci a = { 31, 0xffff, 2 /* HCI_CHANNEL_MONITOR */ };
    int s = socket(31, SOCK_RAW, 1);
    uint8_t b[2048];
    static uint16_t bnep_cid_tx[8], bnep_cid_rx[8];
    if (s < 0 || bind(s, (void *)&a, sizeof a) < 0) { perror("monitor"); return 1; }
    setvbuf(stdout, NULL, _IOLBF, 0);
    for (;;) {
        int n = read(s, b, sizeof b), i;
        uint16_t op; uint8_t *d; int len;
        struct timespec ts;
        if (n < 6) continue;
        op = b[0] | b[1] << 8; d = b + 6; len = n - 6;
        clock_gettime(CLOCK_MONOTONIC, &ts);
        if (op == 2 && len >= 3) {                          /* command sent */
            printf("%ld.%03ld CMD 0x%04x len %d:", (long)ts.tv_sec, (long)(ts.tv_nsec / 1000000), d[0] | d[1] << 8, d[2]);
            for (i = 0; i < d[2] && i < 32; i++) printf(" %02x", d[3 + i]);
            printf("\n");
        }
        if (op == 3 && len >= 6 && d[0] == 0x0e)
            printf("%ld.%03ld CMD COMPLETE 0x%04x status 0x%02x\n", (long)ts.tv_sec, (long)(ts.tv_nsec / 1000000), d[3] | d[4] << 8, d[5]);
        if (op == 3 && len >= 6 && d[0] == 0x0f)
            printf("%ld.%03ld CMD STATUS 0x%04x status 0x%02x\n", (long)ts.tv_sec, (long)(ts.tv_nsec / 1000000), d[4] | d[5] << 8, d[2]);
        if (op == 3 && len >= 2 && d[0] == 0x05)          /* event: disconnection complete */
            printf("%ld.%03ld HCI disconnect handle %d reason 0x%02x\n", (long)ts.tv_sec, (long)(ts.tv_nsec / 1000000), d[3] | d[4] << 8, d[5]);
        if (op == 3 && len >= 2 && (d[0] == 0x03))
            printf("%ld.%03ld HCI conn complete status 0x%02x handle %d\n", (long)ts.tv_sec, (long)(ts.tv_nsec / 1000000), d[2], d[3] | d[4] << 8);
        if ((op == 4 || op == 5) && len >= 8) {           /* ACL tx (4) / rx (5) */
            const char *dir = op == 4 ? "TX" : "RX";
            int cid = d[6] | d[7] << 8, l2len = d[4] | d[5] << 8;
            uint8_t *p = d + 8;
            if (!(d[1] & 0x10) && (d[1] & 0x20) == 0) { /* continuation fragment */ }
            if (cid == 1 && len >= 12) {
                uint8_t code = p[0];
                printf("%ld.%03ld %s L2CAP sig code 0x%02x id %d:", (long)ts.tv_sec, (long)(ts.tv_nsec / 1000000), dir, code, p[1]);
                if (code == 0x02) printf(" CONN REQ psm 0x%04x scid 0x%04x", p[4] | p[5] << 8, p[6] | p[7] << 8);
                else if (code == 0x03) printf(" CONN RSP dcid 0x%04x scid 0x%04x result %d status %d", p[4] | p[5] << 8, p[6] | p[7] << 8, p[8] | p[9] << 8, p[10] | p[11] << 8);
                else if (code == 0x06) printf(" DISCONN REQ dcid 0x%04x scid 0x%04x", p[4] | p[5] << 8, p[6] | p[7] << 8);
                else if (code == 0x04 || code == 0x05) { printf(" CONFIG"); for (i = 4; i < 4 + (p[2] | p[3] << 8) && i < l2len; i++) printf(" %02x", p[i]); }
                else if (code == 0x01) printf(" REJECT reason %d", p[4] | p[5] << 8);
                else if (code == 0x0a || code == 0x0b) printf(" INFO");
                printf("\n");
            } else if (cid == 4) {
                printf("%ld.%03ld %s ATT len %d:", (long)ts.tv_sec, (long)(ts.tv_nsec / 1000000), dir, l2len);
                for (i = 0; i < l2len && i < 20; i++) printf(" %02x", p[i]);
                printf("\n");
            } else if (cid == 6) {
                printf("%ld.%03ld %s SMP code 0x%02x\n", (long)ts.tv_sec, (long)(ts.tv_nsec / 1000000), dir, p[0]);
            } else if (cid >= 0x40 && l2len < 40) {
                printf("%ld.%03ld %s data cid 0x%04x len %d:", (long)ts.tv_sec, (long)(ts.tv_nsec / 1000000), dir, cid, l2len);
                for (i = 0; i < l2len && i < 24; i++) printf(" %02x", p[i]);
                printf("\n");
            }
        }
        (void)bnep_cid_tx; (void)bnep_cid_rx;
    }
}
