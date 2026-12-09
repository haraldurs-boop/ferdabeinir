/* btstat: per-second Bluetooth ACL statistics from the HCI monitor channel (for finding the
 * tethering bottleneck): packets and bytes each way, the largest packet, completed-packet credits,
 * and the controller's ACL buffer size if a Read Buffer Size reply is seen. Runs for N seconds. */
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>
#include <poll.h>
#include <time.h>
#include <sys/socket.h>

struct sockaddr_hci { sa_family_t f; uint16_t dev, chan; };

int main(int argc, char **argv)
{
    struct sockaddr_hci a = { 31, 0xffff, 2 };
    int s = socket(31, SOCK_RAW, 1), secs = argc > 1 ? atoi(argv[1]) : 20, t = 0;
    long rxp = 0, rxb = 0, txp = 0, txb = 0, nocp = 0, maxrx = 0, maxtx = 0;
    uint8_t b[2048]; time_t last = time(NULL);
    if (s < 0 || bind(s, (void *)&a, sizeof a) < 0) { perror("monitor"); return 1; }
    setvbuf(stdout, NULL, _IOLBF, 0);
    printf("sec  rx_pkts rx_kB  max_rx  tx_pkts tx_kB  max_tx  completed\n");
    while (t < secs) {
        struct pollfd p = { s, POLLIN, 0 };
        if (poll(&p, 1, 200) > 0) {
            int n = read(s, b, sizeof b);
            if (n >= 6) {
                uint16_t op = b[0] | b[1] << 8; uint8_t *d = b + 6; int len = n - 6;
                if (op == 5 && len >= 4) { int l = d[2] | d[3] << 8; rxp++; rxb += l; if (l > maxrx) maxrx = l; }
                if (op == 4 && len >= 4) { int l = d[2] | d[3] << 8; txp++; txb += l; if (l > maxtx) maxtx = l; }
                if (op == 3 && len >= 3 && d[0] == 0x13) { int k, nh = d[2]; for (k = 0; k < nh && 5 + 4 * k < len; k++) nocp += d[5 + 4 * k] | d[6 + 4 * k] << 8; }
                if (op == 3 && len >= 13 && d[0] == 0x0e && d[3] == 0x05 && d[4] == 0x10)
                    printf("controller ACL buffer: %d bytes x %d packets\n", d[6] | d[7] << 8, d[9] | d[10] << 8);
            }
        }
        if (time(NULL) != last) {
            last = time(NULL); t++;
            printf("%3d  %7ld %6ld  %6ld  %7ld %6ld  %6ld  %9ld\n", t, rxp, rxb / 1024, maxrx, txp, txb / 1024, maxtx, nocp);
            rxp = rxb = txp = txb = nocp = maxrx = maxtx = 0;
        }
    }
    return 0;
}
