// Throwaway verification probe (M0-S1). Not part of the app.
// Proves: unprivileged SOCK_DGRAM ICMP echo works, and what happens to our id/checksum.
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <errno.h>
#include <unistd.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <netinet/in.h>
#include <netinet/ip_icmp.h>
#include <arpa/inet.h>
#include <netdb.h>
#include <poll.h>
#include <time.h>

struct echo { uint8_t type, code; uint16_t cksum, id, seq; uint8_t payload[8]; };

static uint16_t cksum(const uint8_t *b, size_t n) {
    uint32_t sum = 0;
    for (size_t i = 0; i + 1 < n; i += 2) sum += (uint32_t)b[i] | ((uint32_t)b[i+1] << 8);
    if (n & 1) sum += b[n-1];
    while (sum >> 16) sum = (sum & 0xffff) + (sum >> 16);
    return (uint16_t)~sum;
}

static double now_ms(void) {
    struct timespec ts; clock_gettime(CLOCK_UPTIME_RAW, &ts);
    return (double)ts.tv_sec * 1000.0 + (double)ts.tv_nsec / 1e6;
}

int main(int argc, char **argv) {
    const char *host = argc > 1 ? argv[1] : "1.1.1.1";
    int count = argc > 2 ? atoi(argv[2]) : 3;
    int timeout_ms = argc > 3 ? atoi(argv[3]) : 1000;

    struct addrinfo hints = {0}, *res = NULL;
    hints.ai_family = AF_INET; hints.ai_socktype = SOCK_DGRAM; hints.ai_protocol = 0;
    int g = getaddrinfo(host, NULL, &hints, &res);
    if (g != 0) { printf("RESOLVE_FAILED %s (%s)\n", host, gai_strerror(g)); return 2; }

    int fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP);
    if (fd < 0) { printf("SOCKET_FAILED errno=%d (%s)\n", errno, strerror(errno)); return 3; }
    printf("SOCKET_OK fd=%d type=SOCK_DGRAM proto=IPPROTO_ICMP uid=%d\n", fd, getuid());

    int ok = 0, lost = 0;
    for (int i = 0; i < count; i++) {
        struct echo p; memset(&p, 0, sizeof p);
        p.type = 8; p.code = 0; p.id = (uint16_t)htons((uint16_t)(getpid() & 0xffff));
        p.seq = (uint16_t)htons((uint16_t)i);
        for (int k = 0; k < 8; k++) p.payload[k] = (uint8_t)(0xa0 + k);
        p.cksum = 0; p.cksum = cksum((const uint8_t *)&p, sizeof p);

        double t0 = now_ms();
        ssize_t s = sendto(fd, &p, sizeof p, 0, res->ai_addr, res->ai_addrlen);
        if (s < 0) { printf("SEND_FAILED errno=%d (%s)\n", errno, strerror(errno)); lost++; continue; }

        struct pollfd pfd = { fd, POLLIN, 0 };
        int pr = poll(&pfd, 1, timeout_ms);
        if (pr == 0) { printf("seq=%d TIMEOUT\n", i); lost++; continue; }
        if (pr < 0) { printf("POLL_FAILED errno=%d (%s)\n", errno, strerror(errno)); lost++; continue; }

        uint8_t buf[192];
        ssize_t r = recv(fd, buf, sizeof buf, 0);
        if (r < 16) { printf("seq=%d SHORT_REPLY r=%zd\n", i, r); lost++; continue; }
        // macOS includes the IPv4 header on a SOCK_DGRAM ICMP socket; strip it when present.
        size_t off = ((buf[0] >> 4) == 4) ? (size_t)(buf[0] & 0x0f) * 4 : 0;
        if (r < (ssize_t)(off + 16)) { printf("seq=%d SHORT_AFTER_IP r=%zd off=%zu\n", i, r, off); lost++; continue; }
        struct echo *reply = (struct echo *)(buf + off);
        if (reply->type != 0) { printf("seq=%d WRONG_TYPE type=%u off=%zu\n", i, reply->type, off); lost++; continue; }
        uint16_t rseq = ntohs(reply->seq), rid = ntohs(reply->id), sid = ntohs(p.id);
        printf("seq=%d reply_seq=%u reply_id=%u sent_id=%u ip_header=%zuB rtt=%.3fms len=%zd %s\n",
               i, rseq, rid, sid, off, now_ms() - t0, r,
               (rid == sid ? "id_preserved" : "id_rewritten_by_kernel"));
        if (rseq != (uint16_t)i) { printf("seq=%d STALE_REPLY\n", i); continue; }
        ok++;
    }

    // Contrast: raw socket should be refused for a normal user.
    int raw = socket(AF_INET, SOCK_RAW, IPPROTO_ICMP);
    printf("RAW_SOCKET %s (errno=%d %s)\n", raw >= 0 ? "UNEXPECTEDLY_ALLOWED" : "refused",
           raw >= 0 ? 0 : errno, raw >= 0 ? "" : strerror(errno));
    if (raw >= 0) close(raw);

    printf("SUMMARY ok=%d lost=%d target=%s\n", ok, lost, host);
    close(fd); freeaddrinfo(res);
    return ok > 0 ? 0 : 4;
}
