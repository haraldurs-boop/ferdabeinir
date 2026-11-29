/*
 * nettest - probe for "silent blackholes" on hotel/captive Wi-Fi.
 *
 * Finds networks where ping and speed look fine but some TCP ports, UDP,
 * large packets or TLS handshakes hang. Every test runs in its own forked
 * child (all in parallel, each with its own timeouts and a hard alarm), and
 * the parent prints one line per test on stdout:
 *
 *     name|result|ms|note
 *
 * result: ok | blocked (refused / timeout) | fail (any other error)
 * ms:     elapsed milliseconds (integer); note: short ASCII.
 * Lines appear in completion order. IPv4 only. mtu needs root (raw socket).
 *
 * Build (host):   gcc -O2 -Wall -o nettest nettest.c -lssl -lcrypto
 * Override CA bundle with -DCA_FILE=\"/etc/ssl/certs/ca-certificates.crt\"
 */
#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <time.h>
#include <signal.h>
#include <sys/types.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <netinet/in.h>
#include <netinet/ip.h>
#include <arpa/inet.h>
#include <netdb.h>
#include <openssl/ssl.h>
#include <openssl/err.h>
#include <openssl/x509v3.h>

#ifndef CA_FILE
#define CA_FILE "/etc/ssl/cert.pem"
#endif

#define TCP_TMO_MS 4000
#define TLS_TMO_S  6
#define HARD_LIMIT_S 20 /* alarm() per child: nothing may outlive this */

enum { RS_OK, RS_BLOCKED, RS_FAIL };
static const char *const RES[] = { "ok", "blocked", "fail" };

static long now_ms(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return ts.tv_sec * 1000L + ts.tv_nsec / 1000000L;
}

/* Child's output pipe; each child is its own process so this is private. */
static int out_fd = 1;

static void emit(const char *name, int res, long t0, const char *note)
{
	char buf[160];
	int n = snprintf(buf, sizeof buf, "%s|%s|%ld|%s\n", name, RES[res],
			 now_ms() - t0, note);
	if (write(out_fd, buf, n) < 0) { /* nothing sensible to do */ }
}

/* Resolve host to an IPv4 sockaddr (port in host order). 0 on success. */
static int resolve(const char *host, int port, struct sockaddr_in *sa)
{
	struct addrinfo hints, *ai = NULL;
	memset(&hints, 0, sizeof hints);
	hints.ai_family = AF_INET;
	hints.ai_socktype = SOCK_STREAM;
	if (getaddrinfo(host, NULL, &hints, &ai) != 0 || !ai)
		return -1;
	memcpy(sa, ai->ai_addr, sizeof *sa);
	sa->sin_port = htons(port);
	freeaddrinfo(ai);
	return 0;
}

/*
 * Resolve + connect with timeout. Returns a blocking connected fd, or -1
 * with res and note set to the classified failure.
 */
static int dial(const char *host, int port, int *res, const char **note)
{
	struct sockaddr_in sa;
	int fd, err = 0;
	socklen_t el = sizeof err;
	struct pollfd p;

	if (resolve(host, port, &sa) < 0) {
		*res = RS_FAIL; *note = "dns"; return -1;
	}
	fd = socket(AF_INET, SOCK_STREAM, 0);
	if (fd < 0) { *res = RS_FAIL; *note = "socket"; return -1; }
	fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK);
	if (connect(fd, (struct sockaddr *)&sa, sizeof sa) < 0) {
		if (errno != EINPROGRESS) { err = errno; goto bad; }
		p.fd = fd; p.events = POLLOUT;
		int r = poll(&p, 1, TCP_TMO_MS);
		if (r == 0) {
			close(fd); *res = RS_BLOCKED; *note = "timeout"; return -1;
		}
		if (r < 0) { err = errno; goto bad; }
		getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &el);
		if (err) goto bad;
	}
	fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) & ~O_NONBLOCK);
	return fd;
bad:
	close(fd);
	if (err == ECONNREFUSED) { *res = RS_BLOCKED; *note = "refused"; }
	else if (err == ETIMEDOUT) { *res = RS_BLOCKED; *note = "timeout"; }
	else if (err == ENETUNREACH || err == EHOSTUNREACH) {
		*res = RS_FAIL; *note = "unreach";
	} else { *res = RS_FAIL; *note = "connerr"; }
	return -1;
}

static void t_tcp(const char *name, const char *host, int port)
{
	long t0 = now_ms();
	int res = RS_OK;
	const char *note = "connected";
	int fd = dial(host, port, &res, &note);
	if (fd >= 0) close(fd);
	emit(name, res, t0, note);
}

/* Fill buf with random bytes (urandom, falling back to rand()). */
static void rnd(unsigned char *buf, int n)
{
	int fd = open("/dev/urandom", O_RDONLY), got = 0;
	if (fd >= 0) {
		got = read(fd, buf, n);
		close(fd);
	}
	if (got != n) {
		srand(getpid() ^ (unsigned)time(NULL));
		for (int i = 0; i < n; i++) buf[i] = rand();
	}
}

/* Send pkt to sa, wait up to tmo_ms for a datagram; returns length or -1. */
static int udp_xchg(int fd, struct sockaddr_in *sa, const unsigned char *pkt,
		    int len, unsigned char *rbuf, int rlen, int tmo_ms,
		    int (*match)(const unsigned char *, int, const unsigned char *),
		    const unsigned char *ctx)
{
	long end = now_ms() + tmo_ms;
	if (sendto(fd, pkt, len, 0, (struct sockaddr *)sa, sizeof *sa) < 0)
		return -1;
	for (;;) {
		long left = end - now_ms();
		struct pollfd p = { fd, POLLIN, 0 };
		if (left <= 0 || poll(&p, 1, (int)left) <= 0)
			return -1;
		int n = recvfrom(fd, rbuf, rlen, 0, NULL, NULL);
		if (n > 0 && match(rbuf, n, ctx))
			return n;
	}
}

static int stun_match(const unsigned char *r, int n, const unsigned char *id)
{
	/* Binding success response 0x0101, same transaction id */
	return n >= 20 && r[0] == 0x01 && r[1] == 0x01 &&
	       memcmp(r + 8, id + 8, 12) == 0;
}

static void t_stun(void)
{
	long t0 = now_ms();
	struct sockaddr_in sa;
	unsigned char req[20] = { 0, 1, 0, 0, 0x21, 0x12, 0xA4, 0x42 };
	unsigned char rb[512];
	struct addrinfo hints, *ai = NULL;
	int fd;

	memset(&hints, 0, sizeof hints);
	hints.ai_family = AF_INET;
	hints.ai_socktype = SOCK_DGRAM;
	if (getaddrinfo("stun.l.google.com", NULL, &hints, &ai) != 0 || !ai) {
		emit("udp_stun", RS_FAIL, t0, "dns"); return;
	}
	memcpy(&sa, ai->ai_addr, sizeof sa);
	freeaddrinfo(ai);
	sa.sin_port = htons(19302);
	rnd(req + 8, 12);
	fd = socket(AF_INET, SOCK_DGRAM, 0);
	if (fd < 0) { emit("udp_stun", RS_FAIL, t0, "socket"); return; }
	for (int i = 0; i < 2; i++) { /* one retry, 1.5 s each */
		if (udp_xchg(fd, &sa, req, 20, rb, sizeof rb, 1500,
			     stun_match, req) > 0) {
			close(fd);
			emit("udp_stun", RS_OK, t0, "response");
			return;
		}
	}
	close(fd);
	emit("udp_stun", RS_BLOCKED, t0, "timeout");
}

/* Skip a (possibly compressed) DNS name; returns new offset or -1. */
static int skip_name(const unsigned char *r, int n, int o)
{
	while (o < n) {
		if (r[o] == 0) return o + 1;
		if ((r[o] & 0xC0) == 0xC0) return o + 2;
		o += r[o] + 1;
	}
	return -1;
}

static int dns_match(const unsigned char *r, int n, const unsigned char *q)
{
	return n >= 12 && r[0] == q[0] && r[1] == q[1] && (r[2] & 0x80);
}

static void t_dns(void)
{
	long t0 = now_ms();
	unsigned char q[64] = { 0, 0, 0x01, 0x00, 0, 1, 0, 0, 0, 0, 0, 0 };
	static const unsigned char tail[] = { 7,'e','x','a','m','p','l','e',
		3,'c','o','m',0, 0,1, 0,1 };
	unsigned char r[512];
	struct sockaddr_in sa;
	int fd, n = -1, qlen = 12 + sizeof tail;
	char note[48] = "reply";

	rnd(q, 2);
	memcpy(q + 12, tail, sizeof tail);
	memset(&sa, 0, sizeof sa);
	sa.sin_family = AF_INET;
	sa.sin_port = htons(53);
	inet_pton(AF_INET, "8.8.8.8", &sa.sin_addr);
	fd = socket(AF_INET, SOCK_DGRAM, 0);
	if (fd < 0) { emit("udp_dns", RS_FAIL, t0, "socket"); return; }
	for (int i = 0; i < 2 && n < 0; i++)
		n = udp_xchg(fd, &sa, q, qlen, r, sizeof r, 2000, dns_match, q);
	close(fd);
	if (n < 0) { emit("udp_dns", RS_BLOCKED, t0, "timeout"); return; }

	if ((r[3] & 0x0F) == 3) { /* NXDOMAIN for example.com: rewriting */
		emit("udp_dns", RS_OK, t0, "hijacked");
		return;
	}
	/* Walk answers; look at A records for private addresses. */
	int an = (r[6] << 8) | r[7], o = 12, hij = 0;
	int qd = (r[4] << 8) | r[5];
	for (int i = 0; i < qd && o >= 0; i++)
		if ((o = skip_name(r, n, o)) >= 0) o += 4;
	for (int i = 0; i < an && o >= 0 && o + 10 <= n; i++) {
		if ((o = skip_name(r, n, o)) < 0 || o + 10 > n) break;
		int type = (r[o] << 8) | r[o + 1], rl = (r[o + 8] << 8) | r[o + 9];
		o += 10;
		if (type == 1 && rl == 4 && o + 4 <= n) {
			const unsigned char *a = r + o;
			if (a[0] == 10 || (a[0] == 172 && (a[1] & 0xF0) == 16) ||
			    (a[0] == 192 && a[1] == 168))
				hij = 1;
			snprintf(note, sizeof note, "%u.%u.%u.%u",
				 a[0], a[1], a[2], a[3]);
		}
		o += rl;
	}
	emit("udp_dns", RS_OK, t0, hij ? "hijacked" : note);
}

static void t_tls(void)
{
	long t0 = now_ms();
	int res = RS_OK;
	const char *note = "handshake";
	int fd = dial("www.google.com", 443, &res, &note);
	SSL_CTX *ctx;
	SSL *ssl;
	struct timeval tv = { TLS_TMO_S, 0 };

	if (fd < 0) { emit("tls_hs", res, t0, note); return; }
	setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
	setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof tv);
	ctx = SSL_CTX_new(TLS_client_method());
	if (!ctx || SSL_CTX_load_verify_locations(ctx, CA_FILE, NULL) != 1) {
		emit("tls_hs", RS_FAIL, t0, "tlserr"); close(fd); return;
	}
	SSL_CTX_set_min_proto_version(ctx, TLS1_2_VERSION);
	SSL_CTX_set_verify(ctx, SSL_VERIFY_PEER, NULL);
	ssl = SSL_new(ctx);
	SSL_set_fd(ssl, fd);
	SSL_set_tlsext_host_name(ssl, "www.google.com");
	SSL_set1_host(ssl, "www.google.com");
	errno = 0;
	if (SSL_connect(ssl) == 1) {
		emit("tls_hs", RS_OK, t0, SSL_get_version(ssl));
	} else if (errno == EAGAIN || errno == EWOULDBLOCK) {
		emit("tls_hs", RS_BLOCKED, t0, "stall");
	} else if (SSL_get_verify_result(ssl) != X509_V_OK) {
		emit("tls_hs", RS_FAIL, t0, "badcert");
	} else {
		emit("tls_hs", RS_FAIL, t0, "tlserr");
	}
	SSL_free(ssl);
	SSL_CTX_free(ctx);
	close(fd);
}

static unsigned short csum(const unsigned char *p, int n)
{
	unsigned long s = 0;
	for (; n > 1; p += 2, n -= 2) s += (p[0] << 8) | p[1];
	if (n) s += p[0] << 8;
	while (s >> 16) s = (s & 0xFFFF) + (s >> 16);
	return (unsigned short)~s;
}

/* Send one DF echo of total IP size `size`; 1 if matching reply arrives. */
static int ping_size(int fd, struct sockaddr_in *dst, int size, int seq)
{
	unsigned char pkt[1500], rb[2048];
	unsigned short id = getpid() & 0xFFFF, c;
	int len = size - 20; /* ICMP header + payload (kernel adds IP hdr) */
	long end;

	memset(pkt, 0xA5, sizeof pkt);
	pkt[0] = 8; pkt[1] = 0; pkt[2] = pkt[3] = 0;
	pkt[4] = id >> 8; pkt[5] = id & 0xFF;
	pkt[6] = seq >> 8; pkt[7] = seq & 0xFF;
	c = csum(pkt, len);
	pkt[2] = c >> 8; pkt[3] = c & 0xFF;
	if (sendto(fd, pkt, len, 0, (struct sockaddr *)dst, sizeof *dst) < 0)
		return 0; /* EMSGSIZE etc: local MTU too small */
	end = now_ms() + 1500;
	for (;;) {
		long left = end - now_ms();
		struct pollfd p = { fd, POLLIN, 0 };
		if (left <= 0 || poll(&p, 1, (int)left) <= 0)
			return 0;
		int n = recv(fd, rb, sizeof rb, 0);
		if (n < 28) continue;
		int ihl = (rb[0] & 0x0F) * 4; /* raw socket includes IP header */
		if (n < ihl + 8 || rb[ihl] != 0) continue; /* echo reply only */
		if (((rb[ihl + 4] << 8) | rb[ihl + 5]) == id &&
		    ((rb[ihl + 6] << 8) | rb[ihl + 7]) == seq)
			return 1;
	}
}

static void t_mtu(void)
{
	long t0 = now_ms();
	static const int sizes[] = { 1500, 1460, 1400, 1300, 1200, 576 };
	struct sockaddr_in dst;
	int fd, pd = IP_PMTUDISC_DO, best = 0;
	char note[16];

	fd = socket(AF_INET, SOCK_RAW, IPPROTO_ICMP);
	if (fd < 0) { emit("mtu", RS_FAIL, t0, "noroot"); return; }
	setsockopt(fd, IPPROTO_IP, IP_MTU_DISCOVER, &pd, sizeof pd);
	memset(&dst, 0, sizeof dst);
	dst.sin_family = AF_INET;
	inet_pton(AF_INET, "1.1.1.1", &dst.sin_addr);
	for (unsigned i = 0; i < sizeof sizes / sizeof *sizes; i++)
		if (ping_size(fd, &dst, sizes[i], i + 1)) {
			best = sizes[i];
			break;
		}
	close(fd);
	snprintf(note, sizeof note, "%d", best);
	if (best == 1500) emit("mtu", RS_OK, t0, note);
	else if (best) emit("mtu", RS_BLOCKED, t0, note);
	else emit("mtu", RS_FAIL, t0, "noicmp");
}

struct test { const char *name; const char *host; int port; };
static const struct test TESTS[] = {
	{ "tcp80", "connectivitycheck.gstatic.com", 80 },
	{ "tcp443", "www.google.com", 443 },
	{ "tcp853", "1.1.1.1", 853 },
	{ "tcp993", "imap.gmail.com", 993 },
	{ "tcp587", "smtp.gmail.com", 587 },
	{ "tcp5228", "mtalk.google.com", 5228 },
	{ "tcp5223", "courier.push.apple.com", 5223 },
	{ "tcp22", "github.com", 22 },
	{ "udp_stun", NULL, 0 },
	{ "udp_dns", NULL, 0 },
	{ "tls_hs", NULL, 0 },
	{ "mtu", NULL, 0 },
};
#define NT ((int)(sizeof TESTS / sizeof TESTS[0]))

int main(void)
{
	int pfd[2], seen[NT];
	char buf[4096];
	int len = 0;

	memset(seen, 0, sizeof seen);
	signal(SIGPIPE, SIG_IGN);
	if (pipe(pfd) < 0) { perror("pipe"); return 1; }
	SSL_library_init();
	SSL_load_error_strings();

	for (int i = 0; i < NT; i++) {
		pid_t pid = fork();
		if (pid < 0) continue;
		if (pid == 0) {
			const struct test *t = &TESTS[i];
			close(pfd[0]);
			out_fd = pfd[1];
			alarm(HARD_LIMIT_S);
			if (t->host) t_tcp(t->name, t->host, t->port);
			else if (!strcmp(t->name, "udp_stun")) t_stun();
			else if (!strcmp(t->name, "udp_dns")) t_dns();
			else if (!strcmp(t->name, "tls_hs")) t_tls();
			else t_mtu();
			_exit(0);
		}
	}
	close(pfd[1]);
	/* Read until all children close the pipe; print complete lines. */
	for (;;) {
		int n = read(pfd[0], buf + len, sizeof buf - 1 - len);
		char *nl;
		if (n <= 0) break;
		len += n;
		buf[len] = 0;
		while ((nl = strchr(buf, '\n'))) {
			*nl = 0;
			puts(buf);
			for (int i = 0; i < NT; i++)
				if (!strncmp(buf, TESTS[i].name, strlen(TESTS[i].name)) &&
				    buf[strlen(TESTS[i].name)] == '|')
					seen[i] = 1;
			len -= nl + 1 - buf;
			memmove(buf, nl + 1, len + 1);
		}
	}
	while (wait(NULL) > 0) { }
	for (int i = 0; i < NT; i++) /* child killed by alarm / crashed */
		if (!seen[i])
			printf("%s|fail|%d|killed\n", TESTS[i].name, HARD_LIMIT_S * 1000);
	return 0;
}
