/*
 * btbridge: connect the Pronto (WCNSS) Bluetooth controller to the Linux Bluetooth stack.
 *
 * The controller talks raw HCI over two SMD ttys without the H4 type byte:
 *   /dev/smd3 = APPS_RIVA_BT_CMD (commands out, events in)
 *   /dev/smd2 = APPS_RIVA_BT_ACL (ACL data both ways)
 * The kernel has no hci_smd driver in this tree, so we register a virtual controller with
 * /dev/vhci (H4 framing: one packet per read/write, type byte first) and copy packets across.
 *
 * Before registering we reset the controller and set a real BD_ADDR (firmware default is
 * 00:00:00:00:5a:ad) with the Qualcomm NVM command 0xFC0B tag 2, then reset again.
 *
 * Usage: btbridge AA:BB:CC:DD:EE:FF
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
#include <poll.h>
#include <errno.h>
#include <termios.h>
#include <signal.h>

#define CMD_DEV "/dev/smd3"
#define ACL_DEV "/dev/smd2"

static int fcmd, facl, fv;

static int open_tty(const char *p)
{
    struct termios t;
    int fd = open(p, O_RDWR | O_NOCTTY);
    if (fd < 0) { fprintf(stderr, "open %s: %s\n", p, strerror(errno)); exit(1); }
    if (tcgetattr(fd, &t) == 0) { cfmakeraw(&t); tcsetattr(fd, TCSANOW, &t); }
    tcflush(fd, TCIOFLUSH);
    return fd;
}

static int write_all(int fd, const unsigned char *b, int n)
{
    while (n > 0) {
        int w = write(fd, b, n);
        if (w < 0) { if (errno == EINTR || errno == EAGAIN) continue; return -1; }
        b += w; n -= w;
    }
    return 0;
}

/* Stream reassembly: SMD ttys are byte streams, packets may arrive split or joined. */
struct rx { unsigned char b[4096]; int n; };
static struct rx revt, racl;

/* returns length of a complete packet at the start of r, or 0 */
static int evt_len(struct rx *r) { return (r->n >= 2 && r->n >= 2 + r->b[1]) ? 2 + r->b[1] : 0; }
static int acl_len(struct rx *r)
{
    int l;
    if (r->n < 4) return 0;
    l = 4 + (r->b[2] | r->b[3] << 8);
    return r->n >= l ? l : 0;
}
static void consume(struct rx *r, int l) { memmove(r->b, r->b + l, r->n - l); r->n -= l; }

static int fill(int fd, struct rx *r)
{
    int n = read(fd, r->b + r->n, sizeof r->b - r->n);
    if (n <= 0) return -1;
    r->n += n;
    return 0;
}

/* send a command and wait for its Command Complete / Status (or any event) up to ms */
static int sync_cmd(const unsigned char *c, int n, int ms, unsigned char *ev, int evmax)
{
    struct pollfd p = { fcmd, POLLIN, 0 };
    int l;
    if (write_all(fcmd, c, n)) return -1;
    while (poll(&p, 1, ms) > 0) {
        if (fill(fcmd, &revt)) return -1;
        while ((l = evt_len(&revt))) {
            int ours = (revt.b[0] == 0x0e && l >= 6 && revt.b[3] == c[0] && revt.b[4] == c[1]) ||
                       (revt.b[0] == 0x0f && l >= 6 && revt.b[4] == c[0] && revt.b[5] == c[1]);
            if (ours) {
                if (ev) memcpy(ev, revt.b, l < evmax ? l : evmax);
                consume(&revt, l);
                return l;
            }
            consume(&revt, l);   /* unrelated event during init: drop */
        }
    }
    return 0;
}

static int parse_addr(const char *s, unsigned char a[6])
{
    unsigned int v[6];
    int i;
    if (sscanf(s, "%x:%x:%x:%x:%x:%x", &v[0], &v[1], &v[2], &v[3], &v[4], &v[5]) != 6) return -1;
    for (i = 0; i < 6; i++) a[i] = v[i];
    return 0;
}

static void init_controller(const unsigned char addr[6])
{
    static const unsigned char reset[] = { 0x03, 0x0c, 0x00 };
    static const unsigned char rdaddr[] = { 0x09, 0x10, 0x00 };
    unsigned char set[12] = { 0x0b, 0xfc, 0x09, 0x01, 0x02, 0x06 };
    unsigned char ev[64];
    int i, l;

    l = sync_cmd(reset, 3, 3000, ev, sizeof ev);
    printf("reset: %s\n", l > 0 && ev[5] == 0 ? "ok" : "FAILED");
    for (i = 0; i < 6; i++) set[6 + i] = addr[5 - i];
    l = sync_cmd(set, 12, 1000, ev, sizeof ev);
    printf("set bdaddr: %s\n", l > 0 ? "answered" : "no answer (normal on Pronto)");
    usleep(200000);
    l = sync_cmd(reset, 3, 3000, ev, sizeof ev);
    printf("reset 2: %s\n", l > 0 && ev[5] == 0 ? "ok" : "FAILED");
    l = sync_cmd(rdaddr, 3, 3000, ev, sizeof ev);
    if (l >= 12)
        printf("bdaddr now %02X:%02X:%02X:%02X:%02X:%02X\n", ev[11], ev[10], ev[9], ev[8], ev[7], ev[6]);
    fflush(stdout);
}

int main(int argc, char **argv)
{
    unsigned char addr[6], b[2048];
    static const unsigned char reg[] = { 0xff, 0x00 };   /* vendor pkt: create BR/EDR+LE controller */
    struct pollfd p[3];
    int l;

    if (argc < 2 || parse_addr(argv[1], addr)) { fprintf(stderr, "usage: btbridge AA:BB:CC:DD:EE:FF\n"); return 1; }
    signal(SIGPIPE, SIG_IGN);
    fcmd = open_tty(CMD_DEV);
    facl = open_tty(ACL_DEV);
    init_controller(addr);

    fv = open("/dev/vhci", O_RDWR);
    if (fv < 0) { perror("open /dev/vhci"); return 1; }
    if (write_all(fv, reg, 2)) { perror("vhci register"); return 1; }
    printf("registered with vhci\n"); fflush(stdout);

    p[0].fd = fv; p[1].fd = fcmd; p[2].fd = facl;
    p[0].events = p[1].events = p[2].events = POLLIN;
    for (;;) {
        if (poll(p, 3, -1) < 0) { if (errno == EINTR) continue; break; }
        if (p[0].revents & (POLLERR | POLLHUP)) { fprintf(stderr, "vhci closed\n"); break; }
        if (p[1].revents & (POLLERR | POLLHUP) || p[2].revents & (POLLERR | POLLHUP)) {
            fprintf(stderr, "smd channel closed (WCNSS restart?)\n"); break;
        }
        if (p[0].revents & POLLIN) {           /* stack -> controller, one packet per read */
            l = read(fv, b, sizeof b);
            if (l <= 0) break;
            if (b[0] == 0x01) { if (write_all(fcmd, b + 1, l - 1)) break; }
            else if (b[0] == 0x02) { if (write_all(facl, b + 1, l - 1)) break; }
            /* 0xff vendor (our own registration reply) and 0x03 SCO: not carried over SMD */
        }
        if (p[1].revents & POLLIN) {           /* events -> stack */
            if (fill(fcmd, &revt)) break;
            while ((l = evt_len(&revt))) {
                b[0] = 0x04; memcpy(b + 1, revt.b, l);
                if (write_all(fv, b, l + 1)) goto out;
                consume(&revt, l);
            }
        }
        if (p[2].revents & POLLIN) {           /* ACL -> stack */
            if (fill(facl, &racl)) break;
            while ((l = acl_len(&racl))) {
                b[0] = 0x02; memcpy(b + 1, racl.b, l);
                if (write_all(fv, b, l + 1)) goto out;
                consume(&racl, l);
            }
        }
    }
out:
    fprintf(stderr, "btbridge exiting\n");
    return 1;   /* supervisor restarts us */
}
