/* Offline test double. Validate the real CLI arguments and own a loopback socket.
 * No proxy protocol, credentials or upstream connection. */
#include <arpa/inet.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

int main(int argc, char **argv) {
#ifdef WITH_SOCKS
    if (argc == 2 && strcmp(argv[1], "-h") == 0) {
        puts("  -socks-mode");
        return 0;
    }
    /* The isolated shell harness supplies the dummy kernel interface. */
    if (argc == 2 && strstr(argv[0], "/hev-socks5-tunnel") &&
        (strstr(argv[1], "/opera-tun.yml") || !strcmp(argv[1], "peer.yml"))) {
        for (;;) pause();
    }
    if (argc == 6 && !strcmp(argv[1], "-socks-mode")) {
        argc--;
        argv++;
    }
#endif
    if (argc != 5 || strcmp(argv[1], "-bind-address") ||
        strcmp(argv[2], "127.0.0.1:18080") || strcmp(argv[3], "-country") ||
        (strcmp(argv[4], "EU") && strcmp(argv[4], "AM") && strcmp(argv[4], "AS")))
        return 2;

    struct sockaddr_in addr = {
        .sin_family = AF_INET, .sin_port = htons(18080),
        .sin_addr.s_addr = htonl(INADDR_LOOPBACK)
    };
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0 || bind(fd, (struct sockaddr *)&addr, sizeof(addr)) || listen(fd, 1))
        return 1;
    for (;;) pause();
}
