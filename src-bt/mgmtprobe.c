/* mgmtprobe: power on hci0 through the kernel mgmt API and print controller info. */
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <poll.h>
#include <sys/socket.h>
#include <stdint.h>

#define BTPROTO_HCI 1
#define HCI_CHANNEL_CONTROL 3
#define HCI_DEV_NONE 0xffff
struct sockaddr_hci { sa_family_t hci_family; uint16_t hci_dev; uint16_t hci_channel; };
struct mgmt_hdr { uint16_t op, idx, len; } __attribute__((packed));

static int s;

static int req(uint16_t op, uint16_t idx, const void *p, uint16_t len, unsigned char *out, int outmax)
{
    unsigned char b[512];
    struct mgmt_hdr *h = (void *)b;
    struct pollfd pf = { 0, POLLIN, 0 };
    h->op = op; h->idx = idx; h->len = len;
    memcpy(b + 6, p, len);
    if (write(s, b, 6 + len) < 0) { perror("write"); return -1; }
    pf.fd = s;
    while (poll(&pf, 1, 5000) > 0) {
        int n = read(s, b, sizeof b);
        uint16_t ev = b[0] | b[1] << 8;
        if (n < 9) continue;
        if ((ev == 1 || ev == 2) && (b[6] | b[7] << 8) == op) {   /* cmd complete / status */
            int st = b[8];
            if (out) memcpy(out, b + 9, n - 9 < outmax ? n - 9 : outmax);
            return st;
        }
        printf("  event 0x%04x len %d\n", ev, n - 6);
    }
    return -2;
}

int main(void)
{
    struct sockaddr_hci a = { 31 /* AF_BLUETOOTH */, HCI_DEV_NONE, HCI_CHANNEL_CONTROL };
    unsigned char r[300], on = 1;
    int st;
    s = socket(31, SOCK_RAW | SOCK_CLOEXEC, BTPROTO_HCI);
    if (s < 0 || bind(s, (void *)&a, sizeof a) < 0) { perror("mgmt socket"); return 1; }
    st = req(0x0001, HCI_DEV_NONE, 0, 0, r, sizeof r);
    printf("mgmt version: st=%d v%d.%d\n", st, r[0], r[1] | r[2] << 8);
    st = req(0x0004, 0, 0, 0, r, sizeof r);
    printf("info: st=%d addr %02X:%02X:%02X:%02X:%02X:%02X hciver %d manuf 0x%04x supported 0x%08x current 0x%08x\n",
           st, r[5], r[4], r[3], r[2], r[1], r[0], r[6], r[7] | r[8] << 8,
           r[9] | r[10] << 8 | r[11] << 16 | r[12] << 24, r[13] | r[14] << 8 | r[15] << 16 | r[16] << 24);
    st = req(0x0005, 0, &on, 1, r, sizeof r);
    printf("set powered: st=%d settings 0x%08x\n", st, r[0] | r[1] << 8 | r[2] << 16 | r[3] << 24);
    return 0;
}
