/* btprobe: send raw HCI commands (no H4 byte) on the Pronto BT command SMD tty and print replies. */
#include <stdio.h>
#include <fcntl.h>
#include <unistd.h>
#include <poll.h>
#include <termios.h>
#include <string.h>

static int fd;

static void cmd(const char *name, const unsigned char *c, int n)
{
    unsigned char buf[300];
    struct pollfd p = { fd, POLLIN, 0 };
    int i, r;
    if (write(fd, c, n) != n) { perror("write"); return; }
    printf("%s TX:", name); for (i = 0; i < n; i++) printf(" %02x", c[i]); printf("\n");
    if (poll(&p, 1, 3000) <= 0) { printf("%s RX: TIMEOUT\n", name); return; }
    usleep(100000);
    r = read(fd, buf, sizeof buf);
    printf("%s RX:", name); for (i = 0; i < r; i++) printf(" %02x", buf[i]); printf("\n");
}

int main(int argc, char **argv)
{
    struct termios t;
    static const unsigned char reset[] = { 0x03, 0x0c, 0x00 };
    static const unsigned char ver[] = { 0x01, 0x10, 0x00 };
    static const unsigned char bdaddr[] = { 0x09, 0x10, 0x00 };
    fd = open(argc > 1 ? argv[1] : "/dev/smd3", O_RDWR | O_NOCTTY);
    if (fd < 0) { perror("open"); return 1; }
    if (tcgetattr(fd, &t) == 0) { cfmakeraw(&t); tcsetattr(fd, TCSANOW, &t); }
    tcflush(fd, TCIOFLUSH);
    cmd("reset", reset, 3);
    cmd("version", ver, 3);
    cmd("bdaddr", bdaddr, 3);
    close(fd);
    return 0;
}
