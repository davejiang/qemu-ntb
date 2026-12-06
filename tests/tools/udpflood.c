// udpflood: N processes send small UDP datagrams to one address as fast as
// they can, to keep ntb_netdev's TX ring full (like iperf3 -u -b0 -l 100 -P N).
// Usage: udpflood <ip> <port> <payload bytes> <processes>
// Runs until killed (killall udpflood: stops the parent and the senders).
// Send errors (ENOBUFS, ENETDOWN while the interface goes away, ...) are
// ignored; the senders back off for a millisecond and go on. They run
// at nice 19.
#include <arpa/inet.h>
#include <netinet/in.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <unistd.h>

#define MAX_UDP_PAYLOAD 65507

int main(int argc, char **argv)
{
	if (argc != 5) {
		fprintf(stderr, "usage: %s ip port bytes procs\n", argv[0]);
		return 2;
	}
	struct sockaddr_in dst = { .sin_family = AF_INET };
	long port = strtol(argv[2], NULL, 10);
	long len = strtol(argv[3], NULL, 10);
	long procs = strtol(argv[4], NULL, 10);
	if (inet_pton(AF_INET, argv[1], &dst.sin_addr) != 1 || port < 1 ||
	    port > 65535 || len < 1 || len > MAX_UDP_PAYLOAD || procs < 1 ||
	    procs > 1000) {
		fprintf(stderr, "%s: bad argument\n", argv[0]);
		return 2;
	}
	dst.sin_port = htons((unsigned short)port);
	/* lowest priority: under a DMA load the senders and their completions
	 * could otherwise starve the test script for a minute */
	if (nice(19) == -1)
		perror("nice");
	static char buf[MAX_UDP_PAYLOAD];
	memset(buf, 0x5a, (size_t)len);

	for (long i = 0; i < procs; i++) {
		if (fork() == 0) {
			int s = socket(AF_INET, SOCK_DGRAM, 0);
			if (s < 0)
				_exit(1);
			for (;;) {
				if (sendto(s, buf, (size_t)len, 0,
					   (struct sockaddr *)&dst,
					   sizeof(dst)) < 0)
					usleep(1000);
			}
		}
	}
	while (wait(NULL) > 0)
		;
	return 0;
}
