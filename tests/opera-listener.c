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
        puts("  -server-selection-timeout duration");
        if (access("legacy", F_OK))
            puts("  -server-selection string\n    selection (first, random, fastest)");
        return 0;
    }
    /* The isolated shell harness supplies the dummy kernel interface. */
    if (argc == 2 && strstr(argv[0], "/hev-socks5-tunnel") &&
        (strstr(argv[1], "/opera-tun.yml") || !strcmp(argv[1], "peer.yml"))) {
        fprintf(stderr, "socks5 tunnel offload: private-fixture\n");
        for (;;) pause();
    }
    if (argc > 1 && !strcmp(argv[1], "-socks-mode")) {
        argc--;
        argv++;
    }
    if (access("legacy", F_OK)) {
        if (argc != 7 || strcmp(argv[5], "-server-selection") || strcmp(argv[6], "first"))
            return 2;
        argc -= 2;
    }
#endif
    int trial = argc == 5 && !strcmp(argv[2], "127.0.0.1:18081");
    if (argc != 5 || strcmp(argv[1], "-bind-address") ||
        (!trial && strcmp(argv[2], "127.0.0.1:18080")) || strcmp(argv[3], "-country") ||
        (strcmp(argv[4], "EU") && strcmp(argv[4], "AM") && strcmp(argv[4], "AS")))
        return 2;

    /* Only the manager runs us in its private working directory. */
    puts("opera-proxy client version 1 is starting...");
    fflush(stdout);
    if (strcmp(argv[4], "EU") && (!access("reject-region", F_OK) ||
        (trial && !access("../../../opera/reject-trial", F_OK)))) {
        fprintf(stderr, "Discover API returned 801 for country %s, token=private-fixture\n", argv[4]);
        for (int i = 0; i < 35; ++i)
            fprintf(stderr, "Discover for country AM returned 0 endpoints on pass #%d: private-fixture\n", i);
        return 1;
    }
    if (!access("slow-selection", F_OK)) {
        fprintf(stderr, "Discovered endpoints: private-fixture. Starting server selection routine\n");
        for (;;) pause();
    }
    if (!access("fail-early", F_OK)) {
        fprintf(stderr, "Failed to start: request token=private-fixture\n");
        return 1;
    }

    if (!access("endpoint", F_OK))
        puts("MAIN    : 2026/12/27 21:12:36 main.go:1026: INFO     Selected endpoint address: 45.60.12.34:443");
    else
        puts("Selected endpoint address: private-fixture");
    fflush(stdout);
    struct sockaddr_in addr = {
        .sin_family = AF_INET, .sin_port = htons(trial ? 18081 : 18080),
        .sin_addr.s_addr = htonl(INADDR_LOOPBACK)
    };
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0 || bind(fd, (struct sockaddr *)&addr, sizeof(addr)) || listen(fd, 1))
        return 1;
    fprintf(stderr, "Init complete. password=private-fixture\n");
    for (;;) pause();
}
