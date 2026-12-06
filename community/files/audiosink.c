/*
 * audiosink - minimal TCP-to-/dev/dsp bridge for the Xiaofang (SN98660).
 *
 * The vendor twowayaudio daemon keeps /dev/dsp open from startup and then
 * fails to open it again per client, so it can never play anything. This
 * just listens on a port and pipes whatever arrives straight to the OSS
 * device, opening it once per connection.
 *
 * The DAC must be enabled first:  /bin/gpio_ms1 -n 7 -m 1 -v 1
 * The device wants 8 kHz 8-bit unsigned mono.
 *
 * build: arm-linux-gcc -static -O2 -o audiosink audiosink.c
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <sys/types.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>

#define DSP "/dev/dsp"
#define BUFSZ 1024

int main(int argc, char **argv)
{
    int port = 8004;
    int srv, one = 1;
    struct sockaddr_in addr;
    char buf[BUFSZ];

    if (argc > 1)
        port = atoi(argv[1]);
    if (port <= 0 || port > 65535) {
        fprintf(stderr, "audiosink: bad port\n");
        return 1;
    }

    srv = socket(AF_INET, SOCK_STREAM, 0);
    if (srv < 0) {
        perror("audiosink: socket");
        return 1;
    }
    setsockopt(srv, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));

    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_ANY);
    addr.sin_port = htons((unsigned short)port);

    if (bind(srv, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        perror("audiosink: bind");
        return 1;
    }
    if (listen(srv, 4) < 0) {
        perror("audiosink: listen");
        return 1;
    }

    fprintf(stderr, "audiosink: listening on %d\n", port);
    fflush(stderr);

    for (;;) {
        struct sockaddr_in peer;
        socklen_t plen = sizeof(peer);
        int cl, fd;
        ssize_t n;

        cl = accept(srv, (struct sockaddr *)&peer, &plen);
        if (cl < 0) {
            if (errno == EINTR)
                continue;
            perror("audiosink: accept");
            sleep(1);
            continue;
        }

        fprintf(stderr, "audiosink: client %s", inet_ntoa(peer.sin_addr));
        fflush(stderr);

        fd = open(DSP, O_WRONLY);
        if (fd < 0) {
            fprintf(stderr, " (cannot open %s: %s)\n", DSP, strerror(errno));
            fflush(stderr);
            close(cl);
            continue;
        }
        fprintf(stderr, "\n");
        fflush(stderr);

        while ((n = read(cl, buf, sizeof(buf))) > 0) {
            ssize_t off = 0;
            while (off < n) {
                ssize_t w = write(fd, buf + off, n - off);
                if (w <= 0) {
                    fprintf(stderr, "audiosink: write failed: %s\n", strerror(errno));
                    break;
                }
                off += w;
            }
            if (off < n)
                break;
        }

        close(fd);
        close(cl);
        fprintf(stderr, "audiosink: client gone\n");
        fflush(stderr);
    }
}
