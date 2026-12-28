#!/bin/sh
# Sourced inside the private PID + network namespaces in linux-netns.sh.
# The tiny UDP server is local to this test. No upstream DNS or package hooks.
[ "$$" = 1 ] && [ "$(readlink /proc/self/ns/net)" != "${1:?parent network namespace required}" ] || exit 1
(
  box="$(mktemp -d)"
  trap 'if [ -n "${server:-}" ]; then kill "$server" 2>/dev/null || :; fi; rm -rf "$box"' 0
  setup_cgi
  token=fixture-token
  . "$FSR_SCRIPTS/opera-routes.sh"
  mkdir "$box/limited"
  for tool in awk cat sleep mktemp rm; do ln -s "$(command -v "$tool")" "$box/limited/$tool"; done
  printf '#!/bin/sh\nexec sleep 20\n' > "$box/limited/nslookup"
  printf '#!/bin/sh\nexit 1\n' > "$box/limited/busybox"
  chmod +x "$box/limited/nslookup" "$box/limited/busybox"
  before="$(date +%s)"
  PATH="$box/limited" fsr_geo_lookup silent.example > "$box/lookup"
  elapsed=$(($(date +%s) - before))
  [ "$elapsed" -ge 3 ] && [ "$elapsed" -lt 7 ] && [ ! -s "$box/lookup" ]
  echo 'PASS: silent geo resolver bounded to 3s without timeout or busybox timeout'

  cc -x c -o "$box/smartdns" - <<'SERVER'
#include <unistd.h>
#include <signal.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <string.h>
static volatile sig_atomic_t answer;
static void enable(int signo) { (void)signo; answer = 1; }
int main(void) {
    struct sockaddr_in addr = {.sin_family=AF_INET, .sin_port=htons(5354),
                               .sin_addr.s_addr=htonl(INADDR_LOOPBACK)}, src;
    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd < 0 || bind(fd, (struct sockaddr *)&addr, sizeof(addr))) return 1;
    signal(SIGUSR1, enable);
    alarm(45);
    for (;;) {
        unsigned char pkt[512];
        socklen_t len = sizeof(src);
        ssize_t n = recvfrom(fd,pkt,sizeof(pkt),0,(struct sockaddr *)&src,&len);
        if (!answer || n < 29 || memcmp(pkt+12,"\7example\3com\0\0\1\0\1",17)) continue;
        static const unsigned char rr[] = {0xc0,12,0,1,0,1,0,0,0,60,0,4,93,184,216,34};
        pkt[2]=0x81; pkt[3]=0x80; pkt[7]=1; pkt[10]=pkt[11]=0;
        memcpy(pkt+29,rr,sizeof(rr));
        sendto(fd,pkt,29+sizeof(rr),0,(struct sockaddr *)&src,len);
    }
}
SERVER
  printf 'SMARTDNS_MODE="local"\nMOD_SMARTDNS="1"\nSMARTDNS_PORT="5354"\n' > "$FSR_CONF"
  printf 'do not overwrite\n' > "$FSR_ETC/smartdns.conf"
  cat >> "$FSR_LIB" <<'MOCKS'
curl() { return 1; }
MOCKS
  sed 's|/tmp/fsr-last-selfcheck|$FSR_RUN/last-selfcheck|g' "$FSR_SCRIPTS/selfcheck.sh" > "$box/check.sh"
  check_dns() {
    FSR_LIB="$FSR_LIB" sh "$box/check.sh" --json > "$box/check.json"
    jq -e --arg state "$1" '.checks[] | select(.id=="dns") | .status==$state' "$box/check.json" >/dev/null
  }
  "$box/smartdns" -c "$box/system.conf" -p "$box/system.pid" &
  server=$!
  echo "$server" > "$FSR_RUN/smartdns.pid"
  sleep 1
  [ "$(fsr_smartdns_state)" = foreign ]
  check_dns warn
  cgi GET status
  jq -e '.config.smartdns_mode=="external" and .config.smartdns_socket=="foreign"
    and .config.mod_smartdns==0 and ([.processes[]? | select(.name=="smartdns" and .running)]|length)==0' "$box/json" >/dev/null
  cgi POST smartdns '{"mode":"local"}'
  expect_failure 409
  cgi POST service_restart '{"service":"smartdns"}'
  expect_failure 409
  grep -qx 'SMARTDNS_MODE="local"' "$FSR_CONF"
  [ ! -e "$FSR_RUN/arm.state" ]
  "$FSR_SCRIPTS/smartdns-sync.sh" apply
  grep -qx 'SMARTDNS_MODE="external"' "$FSR_CONF"
  grep -qx 'MOD_SMARTDNS="0"' "$FSR_CONF"
  grep -qx 'do not overwrite' "$FSR_ETC/smartdns.conf"
  kill -0 "$server"
  kill "$server"; wait "$server" 2>/dev/null || :
  server=""
  printf 'SMARTDNS_MODE="local"\nMOD_SMARTDNS="1"\nSMARTDNS_PORT="5354"\n' > "$FSR_CONF"
  "$box/smartdns" -c "$FSR_ETC/smartdns.conf" -p "$FSR_RUN/smartdns.pid" &
  server=$!
  echo "$server" > "$FSR_RUN/smartdns.pid"
  sleep 1
  [ "$(fsr_smartdns_state)" = owned ]
  check_dns fail
  kill -USR1 "$server"
  check_dns ok
  # The router may have only BusyBox, without dig or BIND's nslookup.
  mkdir "$box/applets"
  for tool in busybox awk cat mktemp rm sleep true; do
    ln -s "$(command -v busybox)" "$box/applets/$tool"
  done
  PATH="$box/applets" SMARTDNS_PORT=5354 fsr_smartdns_answer
  echo 'PASS: genuine BusyBox nslookup receives A from the isolated port'
  echo 'PASS: foreign SmartDNS on 5354 preserved, own silent socket fails until an actual DNS reply'
)
