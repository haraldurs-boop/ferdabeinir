/* dotfwd: tiny DNS-over-TLS forwarder for Ferðabeinir (29 Nov 2026).
 * dnsmasq sends its upstream queries here (127.0.0.1:5053, UDP); each one goes over one kept-open TLS
 * connection (port 853) to Cloudflare or Google, certificate and host name verified against
 * /etc/ssl/cert.pem. Nobody on the hotel network can read or fake the answers.
 * Serial on purpose: dnsmasq caches and the router has a handful of clients.
 * Status for dnsvakt.sh: /run/dot-status "ok|fail <epoch> <upstream>" after every query and probe;
 * a probe (example.com A) every 5 min when idle, so a broken path is noticed without traffic.
 * If both upstreams fail, dnsvakt.sh points dnsmasq back at plain DNS (the router keeps working).
 */
#include <arpa/inet.h>
#include <errno.h>
#include <netinet/in.h>
#include <openssl/err.h>
#include <openssl/ssl.h>
#include <poll.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>

static const struct { const char *ip, *host; } UP[] = { { "1.1.1.1", "cloudflare-dns.com" }, { "8.8.8.8", "dns.google" } };
#define NUP 2
#ifndef CA_FILE
#define CA_FILE "/etc/ssl/cert.pem"
#endif
#ifndef ST_DIR
#define ST_DIR "/run"
#endif
#ifndef PORT
#define PORT 5053
#endif
static SSL_CTX *ctx; static SSL *ssl; static int tfd = -1, cur = 0, badcert = 0;

static void status(int ok) {
    FILE *f = fopen(ST_DIR "/dot-status.tmp", "w"); if (!f) return;
    fprintf(f, "%s %ld %s\n", ok ? "ok" : badcert ? "badcert" : "fail", (long)time(NULL), UP[cur].host); fclose(f);
    rename(ST_DIR "/dot-status.tmp", ST_DIR "/dot-status");
}
static void drop(void) { if (ssl) { SSL_free(ssl); ssl = NULL; } if (tfd >= 0) { close(tfd); tfd = -1; } }

static int connect_up(int i) {
    drop();
    struct sockaddr_in a = { .sin_family = AF_INET, .sin_port = htons(853) };
    inet_pton(AF_INET, UP[i].ip, &a.sin_addr);
    tfd = socket(AF_INET, SOCK_STREAM, 0); if (tfd < 0) return -1;
    struct timeval tv = { 4, 0 };
    setsockopt(tfd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv); setsockopt(tfd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof tv);
    if (connect(tfd, (struct sockaddr *)&a, sizeof a) < 0) { drop(); return -1; }
    ssl = SSL_new(ctx); SSL_set_fd(ssl, tfd);
    SSL_set_tlsext_host_name(ssl, UP[i].host);
    SSL_set1_host(ssl, UP[i].host);                 /* certificate must be for this name */
    SSL_set_verify(ssl, SSL_VERIFY_PEER, NULL);
    /* connected, but the certificate is not the real one: someone on the network is in the middle */
    if (SSL_connect(ssl) != 1) { long v = SSL_get_verify_result(ssl); if (v != X509_V_OK && v != X509_V_ERR_CERT_NOT_YET_VALID && v != X509_V_ERR_CERT_HAS_EXPIRED) badcert = 1; drop(); return -1; }
    if (SSL_get_verify_result(ssl) != X509_V_OK) { badcert = 1; drop(); return -1; }
    cur = i; return 0;
}
static int rd(unsigned char *b, int n) { int g = 0; while (g < n) { int r = SSL_read(ssl, b + g, n - g); if (r <= 0) return -1; g += r; } return 0; }

/* one query over the current connection; -1 = connection broken */
static int ask(const unsigned char *q, int ql, unsigned char *r, int rmax) {
    if (!ssl) return -1;
    unsigned char out[2 + 4096]; out[0] = ql >> 8; out[1] = ql & 255; memcpy(out + 2, q, ql);
    if (SSL_write(ssl, out, ql + 2) != ql + 2) return -1;
    unsigned char lb[2]; if (rd(lb, 2)) return -1;
    int rl = lb[0] << 8 | lb[1]; if (rl > rmax || rl < 12) return -1;
    if (rd(r, rl)) return -1;
    if (r[0] != q[0] || r[1] != q[1]) return -1;    /* id must match */
    return rl;
}
/* try the current connection, then a fresh one to each upstream */
static int resolve(const unsigned char *q, int ql, unsigned char *r, int rmax) {
    int n = ask(q, ql, r, rmax); if (n > 0) { status(1); return n; }
    badcert = 0;
    for (int k = 0; k < NUP; k++) { int i = (cur + k) % NUP;
        if (connect_up(i) == 0 && (n = ask(q, ql, r, rmax)) > 0) { status(1); return n; } }
    drop(); status(0); return -1;
}

#include <signal.h>
int main(void) {
    signal(SIGPIPE, SIG_IGN);   /* a reset TLS connection must not kill the forwarder (29 Nov review) */
    SSL_library_init(); SSL_load_error_strings();
    ctx = SSL_CTX_new(TLS_client_method());
    SSL_CTX_set_min_proto_version(ctx, TLS1_2_VERSION);
    if (!SSL_CTX_load_verify_locations(ctx, CA_FILE, NULL)) { fprintf(stderr, "no /etc/ssl/cert.pem\n"); return 1; }
    int u = socket(AF_INET, SOCK_DGRAM, 0);
    struct sockaddr_in me = { .sin_family = AF_INET, .sin_port = htons(PORT) };
    inet_pton(AF_INET, "127.0.0.1", &me.sin_addr);
    if (bind(u, (struct sockaddr *)&me, sizeof me) < 0) { perror("bind 127.0.0.1:5053"); return 1; }
    /* probe: example.com A, recursion desired */
    static const unsigned char probe[] = { 0x4f, 0x42, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0,
        7, 'e', 'x', 'a', 'm', 'p', 'l', 'e', 3, 'c', 'o', 'm', 0, 0, 1, 0, 1 };
    unsigned char q[4096], r[4096]; time_t last = 0;
    resolve(probe, sizeof probe, r, sizeof r); last = time(NULL);   /* status right away */
    for (;;) {
        struct pollfd p = { u, POLLIN, 0 };
        int pr = poll(&p, 1, 30000);
        if (pr <= 0) { if (time(NULL) - last >= 300) { resolve(probe, sizeof probe, r, sizeof r); last = time(NULL); } continue; }
        struct sockaddr_in from; socklen_t fl = sizeof from;
        int ql = recvfrom(u, q, sizeof q, 0, (struct sockaddr *)&from, &fl);
        if (ql < 12) continue;
        int rl = resolve(q, ql, r, sizeof r);
        if (rl > 0) sendto(u, r, rl, 0, (struct sockaddr *)&from, fl);   /* no answer: dnsmasq times out / retries */
        last = time(NULL);
    }
}
