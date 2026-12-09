/* upprobe: upload speed of the uplink (1 Dec). Sends BYTES of random data as an HTTP POST and times how long
 * the peer takes to ACK them (SIOCOUTQ = bytes not yet acknowledged), so it does not matter when the server
 * answers. Prints "KBIT ACKED MS" (KBIT = acked bits / elapsed ms); exit 0 if any data was acked.
 *   upprobe HOST PATH BYTES TIMEOUT_S */
#include <fcntl.h>
#include <linux/sockios.h>
#include <netdb.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

static long long ms(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1000LL + t.tv_nsec / 1000000; }

int main(int argc, char **argv)
{
    if (argc != 5) { fprintf(stderr, "usage: upprobe HOST PATH BYTES TIMEOUT_S\n"); return 2; }
    long total = atol(argv[3]), tmo = atol(argv[4]) * 1000;
    struct addrinfo h = { 0 }, *ai; h.ai_socktype = SOCK_STREAM;
    if (getaddrinfo(argv[1], "80", &h, &ai)) { printf("0 0 0\n"); return 1; }
    int s = socket(ai->ai_family, SOCK_STREAM, 0);
    struct timeval tv = { 10, 0 }; setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof tv);
    if (connect(s, ai->ai_addr, ai->ai_addrlen)) { printf("0 0 0\n"); return 1; }
    char hdr[512];
    int hl = snprintf(hdr, sizeof hdr, "POST %s HTTP/1.1\r\nHost: %s\r\nContent-Type: application/octet-stream\r\n"
                      "Content-Length: %ld\r\nConnection: close\r\n\r\n", argv[2], argv[1], total);
    if (write(s, hdr, hl) != hl) { printf("0 0 0\n"); return 1; }
    static unsigned char buf[16384];
    int r = open("/dev/urandom", O_RDONLY); if (r >= 0) { if (read(r, buf, sizeof buf) < 0) {} close(r); }
    fcntl(s, F_SETFL, fcntl(s, F_GETFL) | O_NONBLOCK);
    long long t0 = ms(), end = t0 + tmo;
    long sent = 0; int outq = 0;
    while (ms() < end) {
        if (sent < total) {
            long n = total - sent; if (n > (long)sizeof buf) n = sizeof buf;
            ssize_t w = write(s, buf, n);
            if (w > 0) { sent += w; continue; }
        }
        if (ioctl(s, SIOCOUTQ, &outq) == 0 && sent >= total && outq == 0) break;
        struct pollfd p = { s, POLLOUT, 0 }; poll(&p, 1, 20);
    }
    if (ioctl(s, SIOCOUTQ, &outq) != 0) outq = 0;
    long long el = ms() - t0; if (el < 1) el = 1;
    long acked = sent - outq - hl; if (acked < 0) acked = 0;
    printf("%lld %ld %lld\n", acked * 8LL / el, acked, el);
    close(s);
    return acked > 0 ? 0 : 1;
}
