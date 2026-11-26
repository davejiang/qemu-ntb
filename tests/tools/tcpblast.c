// SPDX-License-Identifier: MIT
/*
 * tcpblast: minimal TCP bulk transfer with integrity check, for guests that
 * only have busybox.
 *
 *   tcpblast -l PORT                 receive, print bytes, MiB/s, checksum
 *   tcpblast HOST PORT MIB [SEED]    send MIB MiB of a seeded pseudo-random
 *                                    stream, print bytes, MiB/s, checksum
 *
 * The stream is generated (xorshift64 from SEED), so both sides can print a
 * 64-bit FNV-1a checksum of the bytes they handled; equal checksums and byte
 * counts mean the data arrived intact.
 */
#include <arpa/inet.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

#define BUF (256 * 1024)

static double
now(void)
{
    struct timespec ts;

    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec + ts.tv_nsec / 1e9;
}

static uint64_t
fnv(uint64_t h, const uint8_t *p, size_t n)
{
    while (n--) {
        h ^= *p++;
        h *= 0x100000001b3ULL;
    }
    return h;
}

static void
report(const char *what, uint64_t bytes, double secs, uint64_t sum)
{
    printf("%s bytes=%llu secs=%.3f mibps=%.1f fnv=%016llx\n", what,
           (unsigned long long)bytes, secs,
           secs > 0 ? bytes / 1048576.0 / secs : 0.0, (unsigned long long)sum);
    fflush(stdout);
}

static int
do_listen(int port)
{
    struct sockaddr_in a = { .sin_family = AF_INET, .sin_port = htons(port) };
    static uint8_t buf[BUF];
    uint64_t total = 0, sum = 0xcbf29ce484222325ULL;
    int one = 1, s, c;
    double t0 = 0;
    ssize_t n;

    s = socket(AF_INET, SOCK_STREAM, 0);
    setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
    if (s < 0 || bind(s, (void *)&a, sizeof(a)) < 0 || listen(s, 1) < 0) {
        perror("listen");
        return 1;
    }
    c = accept(s, NULL, NULL);
    if (c < 0) {
        perror("accept");
        return 1;
    }
    while ((n = read(c, buf, sizeof(buf))) > 0) {
        if (!total) {
            t0 = now();
        }
        total += n;
        sum = fnv(sum, buf, n);
    }
    if (n < 0) {
        perror("read");
    }
    report("recv", total, now() - t0, sum);
    return n < 0;
}

static int
do_send(const char *host, int port, uint64_t mib, uint64_t seed)
{
    struct sockaddr_in a = { .sin_family = AF_INET, .sin_port = htons(port) };
    static uint8_t buf[BUF];
    uint64_t left = mib << 20, total = 0, sum = 0xcbf29ce484222325ULL;
    uint64_t x = seed ? seed : 0x9e3779b97f4a7c15ULL;
    double t0;
    int s;

    if (inet_pton(AF_INET, host, &a.sin_addr) != 1) {
        fprintf(stderr, "bad address %s\n", host);
        return 1;
    }
    s = socket(AF_INET, SOCK_STREAM, 0);
    if (s < 0 || connect(s, (void *)&a, sizeof(a)) < 0) {
        perror("connect");
        return 1;
    }
    t0 = now();
    while (left) {
        size_t chunk = left < BUF ? left : BUF;
        size_t off = 0;

        for (size_t i = 0; i < chunk; i += 8) {
            x ^= x << 13; x ^= x >> 7; x ^= x << 17;
            memcpy(buf + i, &x, chunk - i < 8 ? chunk - i : 8);
        }
        sum = fnv(sum, buf, chunk);
        while (off < chunk) {
            ssize_t n = write(s, buf + off, chunk - off);

            if (n <= 0) {
                perror("write");
                return 1;
            }
            off += n;
        }
        left -= chunk;
        total += chunk;
    }
    shutdown(s, SHUT_WR);
    {
        char tmp;   /* wait for the receiver to close: all data consumed */
        while (read(s, &tmp, 1) > 0) {
        }
    }
    report("send", total, now() - t0, sum);
    close(s);
    return 0;
}

int
main(int argc, char **argv)
{
    if (argc == 3 && !strcmp(argv[1], "-l")) {
        return do_listen(atoi(argv[2]));
    }
    if (argc == 4 || argc == 5) {
        return do_send(argv[1], atoi(argv[2]), strtoull(argv[3], NULL, 0),
                       argc == 5 ? strtoull(argv[4], NULL, 0) : 0);
    }
    fprintf(stderr, "usage: %s -l PORT | %s HOST PORT MIB [SEED]\n", argv[0], argv[0]);
    return 2;
}
