#define _GNU_SOURCE
#include "cnet.h"
#include <arpa/inet.h>
#include <arpa/nameser.h>
#include <errno.h>
#include <fcntl.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <netdb.h>
#include <netinet/in.h>
#include <poll.h>
#include <resolv.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1e3 + t.tv_nsec / 1e6; }

static socklen_t address(const char *ip, int port, struct sockaddr_storage *s) {
    memset(s, 0, sizeof *s);
    struct sockaddr_in *a = (struct sockaddr_in *)s;
    if (inet_pton(AF_INET, ip, &a->sin_addr) == 1) { a->sin_family = AF_INET; a->sin_port = htons((uint16_t)port); return sizeof *a; }
    struct addrinfo h = {0}, *r = NULL;                                          // auch fe80::1%en0
    h.ai_flags = AI_NUMERICHOST; h.ai_family = AF_INET6;
    if (getaddrinfo(ip, NULL, &h, &r) != 0 || !r) return 0;
    memcpy(s, r->ai_addr, r->ai_addrlen);
    ((struct sockaddr_in6 *)s)->sin6_port = htons((uint16_t)port);
    socklen_t n = r->ai_addrlen;
    freeaddrinfo(r);
    return n;
}

static void text(const struct sockaddr *s, char out[46]) {
    out[0] = 0;
    if (s->sa_family == AF_INET) inet_ntop(AF_INET, &((const struct sockaddr_in *)s)->sin_addr, out, 46);
    else if (s->sa_family == AF_INET6) inet_ntop(AF_INET6, &((const struct sockaddr_in6 *)s)->sin6_addr, out, 46);
}

static int open_socket(int family, int type, int protocol) {
    int fd = socket(family, type, protocol);
    if (fd < 0) return -1;
    fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK);
    fcntl(fd, F_SETFD, FD_CLOEXEC);
#ifdef SO_NOSIGPIPE
    int on = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
#endif
    return fd;
}

#ifdef MSG_NOSIGNAL
#define QUIET MSG_NOSIGNAL
#else
#define QUIET 0
#endif

/* ---------- Ping ---------- */

#define SIZE 40                                                                  // 8 Kopf, 8 Kennung dieses Aufrufs, Rest Füllung

static uint16_t sum(const uint8_t *b, int n) {
    uint32_t s = 0;
    for (int i = 0; i + 1 < n; i += 2) s += (uint32_t)(b[i] << 8 | b[i + 1]);
    while (s >> 16) s = (s & 0xffff) + (s >> 16);
    return (uint16_t)~s;
}

int cnet_echo(struct cnet_echo *e, int n, int gap, int wait) {
    struct sockaddr_storage to;
    if (n < 1 || !address(e[0].ip, 0, &to)) return EINVAL;
    int six = to.ss_family == AF_INET6, bad = 0, sent = 0, open = n;
    int fd = open_socket(to.ss_family, SOCK_DGRAM, six ? IPPROTO_ICMPV6 : IPPROTO_ICMP);
    if (fd < 0) return errno;
    int big = 512 * 1024;
    setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &big, sizeof big);
    double *at = calloc((size_t)n, sizeof *at);
    uint8_t mark[10];
    for (int i = 0; i < 10; i++) mark[i] = (uint8_t)(rand() ^ (int)(now() * 1000) >> i);
    for (int i = 0; i < n; i++) { e[i].ms = -1; e[i].kind = 0; e[i].from[0] = 0; }
    double next = now(), end = 0;
    while (at) {
        double t = now();
        if (sent < n && t >= next) {
            uint8_t b[SIZE] = {0};
            b[0] = six ? 128 : 8;
            b[4] = mark[8]; b[5] = mark[9]; b[6] = (uint8_t)(sent >> 8); b[7] = (uint8_t)sent;
            memcpy(b + 8, mark, 8);
            if (!six) { uint16_t c = sum(b, SIZE); b[2] = (uint8_t)(c >> 8); b[3] = (uint8_t)c; }
            int ttl = e[sent].ttl > 0 ? e[sent].ttl : 64;
            setsockopt(fd, six ? IPPROTO_IPV6 : IPPROTO_IP, six ? IPV6_UNICAST_HOPS : IP_TTL, &ttl, sizeof ttl);
            socklen_t len = address(e[sent].ip, 0, &to);
            at[sent] = now();
            if (len && sendto(fd, b, SIZE, 0, (struct sockaddr *)&to, len) < 0) { if (errno != ENOBUFS) bad = errno; }
            sent++;
            next = t + gap;
            if (sent == n) end = now() + wait;
        }
        t = now();
        if (sent == n && (t >= end || open <= 0)) break;
        double until = sent < n ? next : end;
        struct pollfd p = {fd, POLLIN, 0};
        if (poll(&p, 1, until > t ? (int)(until - t) + 1 : 0) <= 0) continue;
        for (;;) {
            uint8_t raw[1500], *b = raw;
            struct sockaddr_storage from; socklen_t fl = sizeof from;
            ssize_t got = recvfrom(fd, raw, sizeof raw, 0, (struct sockaddr *)&from, &fl);
            if (got < 0) break;
            double arrived = now();
            if (!six && got > 20 && b[0] >> 4 == 4) { int h = (b[0] & 15) * 4; b += h; got -= h; }   // Apple liefert den IP-Kopf mit
            if (got < 8) continue;
            int seq = -1, kind = 0;
            if (b[0] == (six ? 129 : 0) && got >= 16 && memcmp(b + 8, mark, 8) == 0) { seq = b[6] << 8 | b[7]; kind = 1; }
            else if (six ? (b[0] == 3 || b[0] == 1) : (b[0] == 11 || b[0] == 3)) {                     // unterwegs abgelaufen oder nicht zustellbar: Unser Paket steckt darin
                uint8_t *in = b + 8; ssize_t left = got - 8;
                int h = six ? 40 : left > 20 ? (in[0] & 15) * 4 : 0;
                if (h && left >= h + 8 && in[h + 4] == mark[8] && in[h + 5] == mark[9]) { seq = in[h + 6] << 8 | in[h + 7]; kind = 2; }
            }
            if (seq < 0 || seq >= sent || e[seq].kind) continue;
            e[seq].kind = kind;
            e[seq].ms = arrived - at[seq];
            text((struct sockaddr *)&from, e[seq].from);
            open--;
        }
    }
    free(at);
    close(fd);
    return open == n ? bad : 0;
}

/* ---------- Ports ---------- */

void cnet_ports(struct cnet_port *p, int n, int wait, void *context, void (*step)(void *, int)) {
    enum { MOST = 120 };                                                         // iOS erlaubt einer App 256 offene Dateien
    struct pollfd f[MOST]; int who[MOST]; double end[MOST];
    int next = 0, running = 0, done = 0;
    for (int i = 0; i < n; i++) p[i].state = 0;
    while (next < n || running) {
        while (running < MOST && next < n) {
            struct sockaddr_storage a; socklen_t len = address(p[next].ip, p[next].port, &a);
            int fd = len ? open_socket(a.ss_family, SOCK_STREAM, 0) : -1;
            if (fd < 0 && running && (errno == EMFILE || errno == ENFILE)) break;
            int r = fd < 0 ? -1 : connect(fd, (struct sockaddr *)&a, len);
            if (r == 0 || fd < 0 || errno != EINPROGRESS) {
                p[next].state = r == 0 ? 1 : fd >= 0 && errno == ECONNREFUSED ? 2 : 0;
                if (fd >= 0) close(fd);
                next++; done++;
                if (step) step(context, done);
                continue;
            }
            f[running] = (struct pollfd){fd, POLLOUT, 0}; who[running] = next++; end[running++] = now() + wait;
        }
        if (!running) continue;
        poll(f, (nfds_t)running, 50);
        double t = now();
        for (int i = running - 1; i >= 0; i--) {
            if (!f[i].revents && t < end[i]) continue;
            if (f[i].revents) {
                int e = 0; socklen_t l = sizeof e;
                getsockopt(f[i].fd, SOL_SOCKET, SO_ERROR, &e, &l);
                p[who[i]].state = e == 0 ? 1 : e == ECONNREFUSED ? 2 : 0;
            }
            close(f[i].fd);
            running--;
            f[i] = f[running]; who[i] = who[running]; end[i] = end[running];
            done++;
            if (step) step(context, done);
        }
    }
}

/* ---------- Adressen ---------- */

int cnet_resolve(const char *host, char out[46]) {
    struct addrinfo h = {0}, *r = NULL;
    h.ai_socktype = SOCK_STREAM;
    if (!host[0] || getaddrinfo(host, NULL, &h, &r) != 0) return -1;
    struct addrinfo *best = r;
    for (struct addrinfo *a = r; a; a = a->ai_next) if (a->ai_family == AF_INET) { best = a; break; }
    if (best) text(best->ai_addr, out);
    freeaddrinfo(r);
    return best && out[0] ? 0 : -1;
}

int cnet_dns(char out[46]) {
    struct __res_state s;
    memset(&s, 0, sizeof s);
    out[0] = 0;
    if (res_ninit(&s) != 0) return -1;
#ifdef __APPLE__
    union res_sockaddr_union a[MAXNS];
    int n = res_getservers(&s, a, MAXNS);
    for (int i = 0; i < n && !out[0]; i++) text((struct sockaddr *)&a[i], out);
    res_ndestroy(&s);
#else
    for (int i = 0; i < s.nscount && !out[0]; i++) if (s.nsaddr_list[i].sin_family == AF_INET) text((struct sockaddr *)&s.nsaddr_list[i], out);
    res_nclose(&s);
#endif
    return out[0] ? 0 : -1;
}

int cnet_own(uint32_t *ip, int *prefix) {
    struct ifaddrs *all = NULL;
    int rank = 0;
    if (getifaddrs(&all) != 0) return -1;
    for (struct ifaddrs *i = all; i; i = i->ifa_next) {
        if (!i->ifa_addr || !i->ifa_netmask || i->ifa_addr->sa_family != AF_INET || !(i->ifa_flags & IFF_UP) || i->ifa_flags & (IFF_LOOPBACK | IFF_POINTOPOINT)) continue;
        uint32_t a = ntohl(((struct sockaddr_in *)i->ifa_addr)->sin_addr.s_addr), m = ntohl(((struct sockaddr_in *)i->ifa_netmask)->sin_addr.s_addr);
        int r = a >> 16 == 0xa9fe ? 1 : strcmp(i->ifa_name, "en0") == 0 ? 3 : 2;    // en0 = WLAN; selbst vergebene Adressen (169.254) zuletzt
        if (r <= rank) continue;
        rank = r; *ip = a; *prefix = __builtin_popcount(m);
    }
    freeifaddrs(all);
    return rank ? 0 : -1;
}

/* ---------- Verbindungen ---------- */

int cnet_tcp(const char *ip, int port, int wait) {
    struct sockaddr_storage a; socklen_t len = address(ip, port, &a);
    if (!len) { errno = EINVAL; return -1; }
    int fd = open_socket(a.ss_family, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    int e = 0;
    if (connect(fd, (struct sockaddr *)&a, len) != 0) {
        e = errno;
        if (e == EINPROGRESS) {
            struct pollfd p = {fd, POLLOUT, 0};
            socklen_t l = sizeof e;
            if (poll(&p, 1, wait) <= 0) e = ETIMEDOUT; else getsockopt(fd, SOL_SOCKET, SO_ERROR, &e, &l);
        }
    }
    if (e) { close(fd); errno = e; return -1; }
    return fd;
}

int cnet_udp(const char *ip, int port) {
    struct sockaddr_storage a; socklen_t len = address(ip, port, &a);
    int fd = len ? open_socket(a.ss_family, SOCK_DGRAM, 0) : -1;
    if (fd >= 0 && connect(fd, (struct sockaddr *)&a, len) != 0) { close(fd); return -1; }   // verbunden: nur Antworten dieser Gegenstelle
    return fd;
}

int cnet_write(int fd, const uint8_t *data, size_t n, int wait) {
    double end = now() + wait;
    while (n) {
        ssize_t w = send(fd, data, n, QUIET);
        if (w > 0) { data += w; n -= (size_t)w; continue; }
        if (errno != EAGAIN && errno != EWOULDBLOCK) return -1;
        struct pollfd p = {fd, POLLOUT, 0};
        double left = end - now();
        if (left <= 0 || poll(&p, 1, (int)left + 1) <= 0) return -1;
    }
    return 0;
}

int cnet_read(int fd, uint8_t *data, size_t n, int wait) {
    struct pollfd p = {fd, POLLIN, 0};
    if (wait <= 0 || poll(&p, 1, wait) <= 0) return -1;
    ssize_t r = recv(fd, data, n, 0);
    return r < 0 ? -1 : (int)r;
}

void cnet_close(int fd) { if (fd >= 0) close(fd); }
