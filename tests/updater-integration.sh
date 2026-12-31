#!/bin/sh
# Direct runs create a private installation with offline fixtures. The Linux
# CI parent also exercises actual processes and sockets in its PID/net namespaces.
set -eu
kernel_tests=0
if [ "${0##*/}" = updater-integration.sh ]; then
  ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
  box="$(mktemp -d "${TMPDIR:-/tmp}/fsr-integration.XXXXXX")"
  trap 'rm -rf "$box"' 0
  TEST_JQ="$(command -v jq)"
  export TEST_JQ
  . "$ROOT/tests/cgi-fixture.sh"
  setup_cgi
  token=""
  origin=http://router
  bearer="Bearer fixture-token"
  cat >> "$FSR_LIB" <<'STUB'
pidof() { if [ -f "$FSR_RUN/foreign" ]; then echo 999999; else return 1; fi; }
fsr_owns_smartdns() { return 1; }
ip() { return 1; }
STUB
  # Git for Windows uses native jq, and ships unzip but not always zip.
  case "$(uname -s)" in
    MSYS*|MINGW*)
      jq() { "$TEST_JQ" -b "$@"; }
      printf '\njq() { "$TEST_JQ" -b "$@"; }\n' >> "$FSR_LIB"
      if ! command -v zip >/dev/null 2>&1; then
        bsdtar="$(cygpath -u "$SYSTEMROOT")/System32/tar.exe"
        zip() { shift; "$bsdtar" -a -cf "$@"; }
      fi ;;
  esac
  printf '\nfsr_update_dns_socket() { [ -e "$FSR_RUN/socket" ]; }\n' >> "$FSR_SCRIPTS/updater.sh"
else
  [ "$$" = 1 ] && [ "$FSR_SCRIPTS" = "$box/share/scripts" ] &&
    [ "$FSR_RUN" = "$box/run" ] && [ "$TEST_PLATFORM" = openwrt ] || exit 1
  kernel_tests=1
fi
echo "Testing the updater CGI against offline release fixtures"
export releases="$box/releases"
mkdir -p "$releases" "$FSR_SHARE/bin" "$FSR_USQUE_DIR"
cat >> "$FSR_LIB" <<'MOCKS'
FSR_INIT="$FSR_RUN/init"
fsr_detect_arch() { if [ -f "$releases/cpu" ]; then cat "$releases/cpu"; else echo arm64; fi; }
fsr_warp_link_up() { [ "$1" = usque0 ] && [ -e "$releases/usque-link-up" ]; }
curl() {
  output="" limit="" iface=""
  while [ "$#" -gt 1 ]; do
    case "$1" in
      -m) limit="$2"; shift ;;
      -o) output="$2"; shift ;;
      --interface) iface="$2"; shift ;;
    esac
    shift
  done
  case "$1" in
    'http://127.0.0.1:18095/cgi-bin/api.cgi?action=status&lite=1')
      [ -f "$output" ] && [ "$limit" -le 3 ] && [ -d "$FSR_RUN/update.lock" ] || return 1
      mode="$(cat "$releases/mode")"
      if [ -e "$FSR_RUN/restarted" ]; then
        echo old >> "$FSR_RUN/probes"
        if [ "$mode" = recovery_unhealthy ]; then
          echo '{"ok":false}' > "$output"
        else
          printf '{"ok":true,"version":"%s"}\n' "$FSR_VERSION" > "$output"
        fi
      else
        echo new >> "$FSR_RUN/probes"
        case "$mode" in
          http_failed) echo 503; return ;;
          empty_200) : > "$output" ;;
          stale_version) printf '{"ok":true,"version":"%s"}\n' "$FSR_VERSION" > "$output" ;;
          retry)
            if [ "$(wc -l < "$FSR_RUN/probes")" -lt 2 ]; then echo 302; return; fi
            echo '{"ok":true,"version":"9.0.0"}' > "$output" ;;
          *) return 1 ;;
        esac
      fi
      echo 200 ;;
    https://api.github.com/repos/Dens777666555/fsr/releases/latest)
      [ "$limit" = 5 ] && cat "$releases/fsr.json" ;;
    https://api.github.com/repos/Diniboy1123/usque/releases/latest)
      [ "$limit" = 5 ] && cat "$releases/usque.json" ;;
    https://github.com/Dens777666555/fsr/releases/download/v9.0.0/*|\
    https://github.com/Diniboy1123/usque/releases/download/v2.0.0/*)
      if [ -e "$releases/fallback-only" ] && [ "$iface" != usque0 ]; then return 1; fi
      cp "$releases/${1##*/}" "$output" ;;
    *) return 1 ;;
  esac
}
opkg() {
  echo "$*" >> "$FSR_RUN/opkg.calls"
  case "$*" in
    "status smartdns") cat "$releases/status" ;;
    update) [ ! -e "$releases/feed-failure" ] ;;
    list-upgradable) echo 'smartdns - 1-r1 - 1-r2' ;;
    "upgrade smartdns")
      [ -s "$FSR_RUN/arm.state" ] || return 1
      case "$(cat "$releases/upgrade")" in
        unchanged) return 0 ;;
        missing) : > "$releases/status" ;;
        *) printf 'Package: smartdns\nVersion: 1-r2\nStatus: install user installed\n' > "$releases/status" ;;
      esac ;;
    *) return 1 ;;
  esac
}
MOCKS
cat > "$FSR_RUN/init" <<'INIT'
#!/bin/sh
if [ "$1" = restart ]; then
  echo restart > "$FSR_RUN/restarted"
  [ "$(cat "$releases/mode")" != recovery_failed ] || exit 1
  exit 0
fi
[ "$1" = restart_tunnel ] || exit 1
[ -e "$releases/restart-failure" ] || exit 0
rm "$releases/restart-failure"
exit 1
INIT
printf '{}\n' > "$FSR_USQUE_DIR/config.json"
echo 'Managed by FSR' > "$FSR_ETC/usque.owned"
echo old-hook > "$FSR_USQUE_DIR/on-connect.sh"
printf '#!/bin/sh\necho "usque version: v1.0.0"\n' > "$FSR_USQUE_BIN"
chmod 755 "$FSR_USQUE_BIN" "$FSR_RUN/init"
echo '{"tag_name":"v2.0.0","assets":[{"name":"usque_2.0.0_linux_arm64.zip"},{"name":"checksums.txt"}]}' > "$releases/usque.json"
printf 'Package: smartdns\nVersion: 1-r1\nStatus: install user installed\n' > "$releases/status"
confirm_update() {
  backup="$(awk '{print $2}' "$FSR_RUN/arm.state")"
  grep -Fq "REASON=Перед обновлением $1" "$FSR_BACKUP/$backup/meta.txt"
  confirm_change
}
for action in fsr_update_install usque_update_install smartdns_update_install; do
  cgi GET "$action"
  expect_failure 405
  bearer="" cgi POST "$action"
  expect_failure 403
done

# FSR offline, invalid metadata and equal version must never become update offers.
for tag in '' '../invalid' "v$FSR_VERSION"; do
  if [ -n "$tag" ]; then printf '{"tag_name":"%s"}\n' "$tag" > "$releases/fsr.json"; fi
  cgi POST check_all_updates
  jq -e --arg current "$FSR_VERSION" --arg tag "$tag" '
    .ok and (.items|length)==4 and .items[0].current==$current and
    (.items[0].available|not) and .items[0].failed==($tag!=("v"+$current)) and
    .items[2].available and .items[3].available' "$box/json" >/dev/null
done
cgi POST fsr_update_install
expect_failure 409
echo '{"tag_name":"v9.0.0"}' > "$releases/fsr.json"
cgi POST check_all_updates
jq -e '.items[0].available and .items[0].latest=="v9.0.0"' "$box/json" >/dev/null

# Follow the complete CGI path, including checksums over real malicious archive names.
archive=fsr-v9.0.0.tar.gz
cat > "$releases/install.sh" <<'INSTALL'
#!/bin/sh
[ "$1" = --adopt ] && [ "$FSR_SELF_UPDATE" = 1 ] && [ -d "$FSR_RUN/update.lock" ] || exit 1
[ -s "$FSR_RUN/prev-fsr/share/.installed" ] && [ -x "$FSR_RUN/prev-fsr/init" ] || exit 1
echo done > "$FSR_RUN/installed"
echo new > "$FSR_SHARE/.installed"
touch "$FSR_SHARE/new-file"
echo new-hook > "$FSR_ETC/usque/on-connect.sh"
echo new-hook > "$FSR_ETC/usque/on-disconnect.sh"
rm -f "$FSR_SHARE/old-file"
printf '#!/bin/sh\necho new\n' > "$FSR_BIN/fsr"
if [ "$(cat "$releases/mode")" != retry ]; then
  printf '#!/bin/sh\nexit 1\n' > "$FSR_RUN/init"
fi
case "$(cat "$releases/mode")" in install_failed|recovery_failed|recovery_unhealthy) exit 1 ;; esac
INSTALL
touch "$releases/entry"
for name in '../outside' "$box/absolute"; do
  (cd "$releases" && tar -czf "$archive" --transform="s|^entry$|$name|" install.sh entry &&
    sha256sum "$archive" > SHA256SUMS)
  cgi POST fsr_update_install
  expect_failure 422
  jq -e '.code=="unsafe_archive"' "$box/json" >/dev/null
done
(cd "$releases" && tar -czf "$archive" install.sh && printf '%064d  %s\n' 0 "$archive" > SHA256SUMS)
cgi POST fsr_update_install
expect_failure 422
jq -e '.code=="integrity_failed"' "$box/json" >/dev/null
rm "$releases/SHA256SUMS"
cgi POST fsr_update_install
expect_failure 502
[ ! -e "$FSR_RUN/installed" ] && [ ! -e "$box/absolute" ] && [ ! -e "$FSR_RUN/arm.state" ] || exit 1
(cd "$releases" && sha256sum "$archive" > SHA256SUMS)
printf 'FSR_PORT="18095"\n' > "$FSR_CONF"
printf '#!/bin/sh\necho old\n' > "$FSR_BIN/fsr"
chmod 755 "$FSR_BIN/fsr"
echo old > "$FSR_SHARE/.installed"
touch "$FSR_SHARE/old-file"
for web in index.html i18n.js assets.js manifest.json favicon.svg; do
  echo public > "$FSR_WWW/$web"
  chmod 600 "$FSR_WWW/$web"
done
wait_for_update() {
  tries=0
  while [ -d "$FSR_RUN/update.lock" ]; do
    tries=$((tries + 1))
    [ "$tries" -lt 25 ] || return 1
    sleep 1
  done
}

# Fail before invoking the installer if a previous recovery is still pending.
mkdir "$FSR_RUN/prev-fsr"
echo preserve > "$FSR_RUN/prev-fsr/old"
cgi POST fsr_update_install
expect_failure 500
[ "$(cat "$FSR_RUN/prev-fsr/old")" = preserve ] && [ ! -e "$FSR_RUN/installed" ] || exit 1
rm "$FSR_RUN/prev-fsr/old"
rmdir "$FSR_RUN/prev-fsr"

# The successful retry is a GitHub-style archive. Failures above and below
# exercise real extraction and installation of flat releases.
mkdir "$releases/fsr-9.0.0"
cp "$releases/install.sh" "$releases/fsr-9.0.0/"
for mode in install_failed http_failed empty_200 stale_version recovery_failed recovery_unhealthy retry; do
  if [ "$mode" = retry ]; then
    (cd "$releases" && tar -czf "$archive" fsr-9.0.0 && sha256sum "$archive" > SHA256SUMS)
  fi
  echo "$mode" > "$releases/mode"
  rm -f "$FSR_RUN/installed" "$FSR_RUN/probes" "$FSR_RUN/restarted"
  cgi POST fsr_update_install
  grep -q '^Status: 202 ' "$box/response"
  jq -e '.ok and .started and .armed' "$box/json" >/dev/null
  [ -d "$FSR_RUN/update.lock" ] && [ -d "$FSR_RUN/prev-fsr" ] || exit 1
  confirm_update FSR
  wait_for_update
  for web in index.html i18n.js assets.js manifest.json favicon.svg; do
    [ "$(stat -c %a "$FSR_WWW/$web")" = 644 ]
  done
  [ -f "$FSR_RUN/installed" ]
  cgi GET status
  jq -e '.fsr_update | .version=="v9.0.0" and (.ts|type)=="number" and .ts>0' "$box/json" >/dev/null
  [ -z "$(find "$FSR_RUN" -name 'health.*')" ]
  if [ "$mode" = retry ]; then
    grep -qx new-hook "$FSR_USQUE_DIR/on-connect.sh"
  else
    grep -qx old-hook "$FSR_USQUE_DIR/on-connect.sh"
    [ ! -e "$FSR_USQUE_DIR/on-disconnect.sh" ]
  fi
  if [ "$mode" = recovery_failed ] || [ "$mode" = recovery_unhealthy ]; then
    if [ "$mode" = recovery_unhealthy ] && ! grep -qx old "$FSR_RUN/probes"; then
      tail -n 8 "$FSR_RUN/updater.log" >&2
      exit 1
    fi
    jq -e '.fsr_update | .state=="recovery_failed" and .error=="install_failed"' "$box/json" >/dev/null
    grep -q 'snapshot retained' "$FSR_RUN/updater.log"
    [ -f "$FSR_RUN/prev-fsr/share/old-file" ] && [ -x "$FSR_RUN/prev-fsr/init" ] || exit 1
    mv "$FSR_RUN/prev-fsr" "$box/retained-$mode"
    echo "PASS: $mode retains the previous program for manual recovery"
    continue
  fi
  [ ! -e "$FSR_RUN/prev-fsr" ]
  if [ "$mode" = retry ]; then
    jq -e '.fsr_update | .state=="installed" and .error==null' "$box/json" >/dev/null
    [ "$(wc -l < "$FSR_RUN/probes")" -eq 2 ] && [ ! -e "$FSR_RUN/restarted" ] || exit 1
    [ "$("$FSR_BIN/fsr")" = new ] && [ -f "$FSR_SHARE/new-file" ] || exit 1
  else
    reason=http_failed
    if [ "$mode" = install_failed ]; then reason=install_failed; else grep -qx new "$FSR_RUN/probes"; fi
    grep -qx old "$FSR_RUN/probes"
    jq -e --arg reason "$reason" '.fsr_update | .state=="rolled_back" and .error==$reason' "$box/json" >/dev/null
    [ "$(cat "$FSR_RUN/restarted")" = restart ] && [ "$("$FSR_BIN/fsr")" = old ] || exit 1
    [ "$(cat "$FSR_SHARE/.installed")" = old ] && [ -e "$FSR_SHARE/old-file" ] && [ ! -e "$FSR_SHARE/new-file" ] || exit 1
    grep -q "$reason" "$FSR_RUN/updater.log"
    echo "PASS: restored and verified the previous panel after $mode"
  fi
done
echo 'PASS: FSR snapshot, installer failure, JSON status, version check, recovery and retry'

archive=usque_2.0.0_linux_arm64.zip
printf '#!/bin/sh\necho "usque version: v2.0.0"\n' > "$releases/usque"
touch "$box/zip-extra"
(cd "$releases" && zip -q "$archive" usque ../zip-extra && sha256sum "$archive" > checksums.txt)
cgi POST usque_update_install
expect_failure 422
jq -e '.code=="unsafe_archive"' "$box/json" >/dev/null
rm "$releases/$archive"
(cd "$releases" && zip -q "$archive" usque && printf '%064d  %s\n' 0 "$archive" > checksums.txt)
cgi POST usque_update_install
expect_failure 422
jq -e '.code=="integrity_failed"' "$box/json" >/dev/null
mv "$releases/usque.json" "$releases/metadata"
echo '{"tag_name":"v2.0.0","assets":[{"name":"checksums.txt"},{"name":"usque_2.0.0_linux_mips.zip"}]}' > "$releases/usque.json"
cgi POST check_all_updates
jq -e '.items[2].failed and (.items[2].available|not)' "$box/json" >/dev/null
cgi POST usque_update_install
expect_failure 409
mv "$releases/metadata" "$releases/usque.json"
mv "$releases/$archive" "$releases/good.zip"
echo 'exit 1' >> "$releases/usque"
(cd "$releases" && zip -q "$archive" usque && sha256sum "$archive" > checksums.txt)
cgi POST usque_update_install
expect_failure 422
mv "$releases/good.zip" "$releases/$archive"
(cd "$releases" && sha256sum "$archive" > checksums.txt)
touch "$FSR_ETC/adopt"
cgi POST usque_update_install
expect_failure 409
rm "$FSR_ETC/adopt"
touch "$releases/restart-failure"
cgi POST usque_update_install
expect_failure 500
jq -e '.code=="restart_failed"' "$box/json" >/dev/null
"$FSR_USQUE_BIN" version | grep -Fq v1.0.0
[ ! -e "$FSR_RUN/arm.state" ]
cgi POST usque_update_install
"$FSR_USQUE_BIN" version | grep -Fq v2.0.0
confirm_update usque
echo 'PASS: usque SHA-256, ZIP paths, ownership, rollback after restart failure and replacement'

# Direct downloads fail while the usque0 link is down; with it up, the
# retry via --interface must succeed and still pass SHA-256 verification.
(cd "$releases" && sha256sum "$archive" > checksums.txt)
printf '#!/bin/sh\necho "usque version: v1.0.0"\n' > "$FSR_USQUE_BIN"
chmod 755 "$FSR_USQUE_BIN"
touch "$releases/fallback-only"
cgi POST usque_update_install
expect_failure 502
"$FSR_USQUE_BIN" version | grep -Fq v1.0.0
touch "$releases/usque-link-up"
cgi POST usque_update_install
"$FSR_USQUE_BIN" version | grep -Fq v2.0.0
confirm_update usque
rm "$releases/fallback-only" "$releases/usque-link-up"
echo 'PASS: usque download falls back to --interface usque0 only when link is up, SHA-256 still enforced'

# Linux can set +x on a foreign ELF. In the isolated copy, emulate only
# the version call and keep the actual ABI and checksum validators.
if [ "$(uname -s)" = Linux ]; then
  . "$ROOT/tests/mips-elf.sh"
  cp "$FSR_SCRIPTS/updater.sh" "$box/orig-updater"
  cp "$FSR_USQUE_BIN" "$box/arm64-usque"
  cp "$releases/fsr.json" "$box/orig-metadata"
  sed 's/^fsr_update_usque_version()/native_usque_version()/' "$box/orig-updater" > "$FSR_SCRIPTS/updater.sh"
  cat >> "$FSR_SCRIPTS/updater.sh" <<'MIPS'
fsr_update_usque_version() {
  if cmp -s "$1" "$releases/soft"; then
    [ -x "$1" ] && [ ! -f "$releases/illegal" ] || return 132
    echo v5.0.0
  else
    native_usque_version "$1"
  fi
}
MIPS
  for cpu in mipsle mips; do
    echo "$cpu" > "$releases/cpu"
    asset="usque-linux-$cpu-softfloat"
    manifest=SHA256SUMS-usque-softfloat
    printf '#!/bin/sh\nexit 132\n' > "$FSR_USQUE_BIN"
    cp "$FSR_USQUE_BIN" "$box/original"
    printf '{"tag_name":"v9.0.0","assets":[{"name":"%s"}]}\n' "$asset" > "$releases/fsr.json"
    cgi POST usque_update_install
    expect_failure 409
    printf '{"tag_name":"v9.0.0","assets":[{"name":"%s"},{"name":"%s"}]}\n' "$asset" "$manifest" > "$releases/fsr.json"
    cgi POST check_all_updates
    jq -e '.items[2] | .available and .current=="SIGILL (132)" and .latest=="v5.0.0"' "$box/json" >/dev/null
    make_mips_elf "$cpu" 3 > "$releases/soft"
    cp "$releases/soft" "$releases/$asset"
    (cd "$releases" && sha256sum "$asset" > "$manifest")
    make_mips_elf "$cpu" 1 > "$releases/$asset"
    cgi POST usque_update_install
    expect_failure 422
    jq -e '.code=="integrity_failed"' "$box/json" >/dev/null
    (cd "$releases" && sha256sum "$asset" > "$manifest")
    cgi POST usque_update_install
    expect_failure 422
    jq -e '.code=="unsafe_archive"' "$box/json" >/dev/null
    cp "$releases/soft" "$releases/$asset"
    (cd "$releases" && sha256sum "$asset" > "$manifest")
    touch "$releases/illegal"
    cgi POST usque_update_install
    expect_failure 422
    cmp "$box/original" "$FSR_USQUE_BIN"
    [ ! -e "$FSR_RUN/arm.state" ]
    rm "$releases/illegal"
    cgi POST usque_update_install
    confirm_update usque
    cmp "$FSR_USQUE_BIN" "$releases/soft"
    cgi POST check_all_updates
    jq -e '.items[2] | .current=="v5.0.0" and (.available|not) and (.failed|not)' "$box/json" >/dev/null
    echo "PASS: $cpu SIGILL repair, missing manifest, tampering, hard float and failed candidate"
  done
  rm "$releases/cpu"
  mv "$box/orig-metadata" "$releases/fsr.json"
  mv "$box/orig-updater" "$FSR_SCRIPTS/updater.sh"
  mv "$box/arm64-usque" "$FSR_USQUE_BIN"

  mv "$FSR_USQUE_DIR/config.json" "$box/usque-config"
  reg="$FSR_RUN/usque-reg.log"
  printf '%s\n' 'registration failed: HTTP 429 user=private-fixture' > "$box/reg"
  ln -s "$box/reg" "$reg"
  cgi POST diag_export
  jq -e '.ok and (.content|contains("usque-reg.log")|not)' "$box/json" >/dev/null
  rm "$reg"
  mv "$box/reg" "$reg"
  cgi POST diag_export
  jq -e '.ok and (.content|contains("HTTP 429")) and (.content|contains("private-fixture")|not)' "$box/json" >/dev/null
  mv "$box/usque-config" "$FSR_USQUE_DIR/config.json"
  cgi POST diag_export
  jq -e '.ok and (.content|contains("usque-reg.log")|not)' "$box/json" >/dev/null
  rm "$reg"
  echo 'PASS: registration diagnostics ignore symlinks and stop at profile creation'
fi

# A foreign S97usque exists, but FSR never installed the binary. Rewrite all
# Keenetic paths only in the private fixture, including D2K's shared busy check.
mkdir -p "$box/opt/etc/init.d" "$box/opt/sbin" "$box/d2k/state" "$box/traffic"
for f in "$FSR_LIB" "$FSR_SCRIPTS/platform.sh" "$FSR_WWW/cgi-bin/api.cgi"; do
  sed "s|/opt/d2k/|$box/d2k/|g;s|/tmp/d2k/|$box/traffic/|g;s|/opt/etc/|$box/opt/etc/|g;s|/opt/sbin/usque|$box/opt/sbin/usque|g" \
    "$f" > "$box/rewrite"
  cat "$box/rewrite" > "$f"
done
TEST_PLATFORM=keenetic_entware
token=fixture-token
rm "$FSR_ETC/usque.owned"
printf '#!/bin/sh\necho "$1" >> "$FSR_RUN/usque.calls"\necho "usque version: v1.0.0"\n' > "$box/opt/sbin/usque"
printf '#!/bin/sh\n# Managed by FSR\necho "$1" >> "$FSR_RUN/keenetic-restarts"\n' > "$box/opt/etc/init.d/S97usque"
chmod 755 "$box/opt/sbin/usque" "$box/opt/etc/init.d/S97usque"
cgi POST usque_update_install
expect_failure 409
jq -e '.code=="unsupported"' "$box/json" >/dev/null
cgi POST check_all_updates
jq -e '.items[2].available==false' "$box/json" >/dev/null
[ ! -e "$FSR_RUN/usque.calls" ] && [ ! -e "$FSR_RUN/keenetic-restarts" ] || exit 1
mkdir -p "$box/opt/etc/usque"
printf '{}\n' > "$box/opt/etc/usque/config.json"
echo 'Managed by FSR' > "$FSR_ETC/usque.owned"
cgi POST usque_update_install
confirm_update usque
[ "$(cat "$FSR_RUN/keenetic-restarts")" = restart ]
"$box/opt/sbin/usque" version | grep -Fq v2.0.0
TEST_PLATFORM=openwrt
token=""
echo 'PASS: Keenetic usque ownership enforced before execution or restart'

if [ "$kernel_tests" = 1 ]; then
  # Use a standalone process. BusyBox sleep may reject argv[0] of smartdns.
  cc -x c -o "$box/smartdns" - <<'STANDIN'
#include <unistd.h>
#include <netinet/in.h>
#include <sys/socket.h>
int main(int argc, char **argv) {
    if (argc == 6) {
        struct sockaddr_in addr = { .sin_family = AF_INET, .sin_port = htons(18554),
                                    .sin_addr.s_addr = htonl(INADDR_LOOPBACK) };
        int fd = socket(AF_INET, SOCK_DGRAM, 0);
        if (fd < 0 || bind(fd, (struct sockaddr *)&addr, sizeof(addr))) return 1;
    }
    alarm(60);
    pause();
    return 0;
}
STANDIN
  "$box/smartdns" -c "$box/system.conf" -p "$box/system.pid" &
  other_dns=$!
  sleep 1
  # A stale FSR PID must not be enough to signal a running foreign instance.
  echo "$other_dns" > "$FSR_RUN/smartdns.pid"
  "$FSR_SCRIPTS/smartdns-sync.sh" stop
  kill -0 "$other_dns"
else
  touch "$FSR_RUN/foreign"
fi
: > "$FSR_RUN/opkg.calls"
cgi POST smartdns_update_install
expect_failure 409
jq -e '.code=="foreign_dns"' "$box/json" >/dev/null
if [ "$kernel_tests" = 1 ]; then
  "$box/smartdns" -c "$FSR_ETC/smartdns.conf" -p "$FSR_RUN/smartdns.pid" &
  owned_dns=$!
  echo "$owned_dns" > "$FSR_RUN/smartdns.pid"
  sleep 1
  fsr_owns_smartdns "$owned_dns"
  "$FSR_SCRIPTS/smartdns-sync.sh" stop
  rc=0; wait "$owned_dns" 2>/dev/null || rc=$?
  [ "$rc" = 143 ]
  kill -0 "$other_dns"
  kill "$other_dns"
  wait "$other_dns" 2>/dev/null || true
else
  rm "$FSR_RUN/foreign"
fi
mv "$releases/status" "$releases/saved"
cgi POST smartdns_update_install
expect_failure 409
mv "$releases/saved" "$releases/status"
if grep -q '^update' "$FSR_RUN/opkg.calls"; then exit 1; fi
touch "$releases/feed-failure"
cgi POST smartdns_update_install
expect_failure 502
[ ! -e "$FSR_RUN/arm.state" ]
if grep -q '^upgrade' "$FSR_RUN/opkg.calls"; then exit 1; fi
rm "$releases/feed-failure"
printf '#!/bin/sh\necho "$*" >> "$FSR_RUN/sync.calls"\n' > "$FSR_SCRIPTS/smartdns-sync.sh"
reset_version() {
  : > "$FSR_RUN/opkg.calls"
  printf 'Package: smartdns\nVersion: 1-r1\nStatus: install user installed\n' > "$releases/status"
  echo "$1" > "$releases/upgrade"
}
close_failed_change() {
  t="$(awk '{print $1}' "$FSR_RUN/arm.state")"
  cgi POST confirm_net "{\"token\":\"$t\"}"
  jq -e '.ok and .confirmed' "$box/json" >/dev/null
}
reset_version unchanged
cgi POST smartdns_update_install
expect_failure 409
jq -e '.code=="unchanged"' "$box/json" >/dev/null
[ ! -e "$FSR_RUN/arm.state" ] && [ ! -e "$FSR_RUN/sync.calls" ] || exit 1
reset_version missing
cgi POST smartdns_update_install
expect_failure 502
jq -e '.code=="version_unknown"' "$box/json" >/dev/null
close_failed_change
reset_version changed
printf 'SMARTDNS_MODE="external"\nMOD_SMARTDNS="1"\n' > "$FSR_CONF"
cgi POST smartdns_update_install
confirm_update SmartDNS
[ ! -e "$FSR_RUN/sync.calls" ]
[ "$(cat "$FSR_RUN/opkg.calls")" = "$(printf 'status smartdns\nupdate\nupgrade smartdns\nstatus smartdns')" ]
if [ "$kernel_tests" = 1 ]; then
  "$box/smartdns" -c "$FSR_ETC/smartdns.conf" -p "$FSR_RUN/smartdns.pid" listen &
  owned_dns=$!
  echo "$owned_dns" > "$FSR_RUN/smartdns.pid"
  sleep 1
  fsr_owns_smartdns "$owned_dns"
fi
for port in 18555 18554; do
  reset_version changed
  printf 'SMARTDNS_MODE="local"\nMOD_SMARTDNS="1"\nSMARTDNS_PORT="%s"\n' "$port" > "$FSR_CONF"
  cgi POST smartdns_update_install
  if [ "$port" = 18555 ]; then
    expect_failure 502
    jq -e '.code=="dns_socket"' "$box/json" >/dev/null
    close_failed_change
    if [ "$kernel_tests" = 0 ]; then touch "$FSR_RUN/socket"; fi
  else
    confirm_update SmartDNS
  fi
done
if [ "$kernel_tests" = 1 ]; then
  kill "$owned_dns"
  wait "$owned_dns" 2>/dev/null || true
fi
[ "$(cat "$FSR_RUN/sync.calls")" = "$(printf 'apply\napply')" ]
[ -z "$(find "$FSR_RUN" "$FSR_SHARE/bin" -name 'update.*' -o -name '*.update.*' -o -name updater.lock)" ]
echo 'PASS: SmartDNS isolation, failed feed, unchanged/missing version and socket check'

# Use private D2K state and a recording stub. A restart may temporarily remove live.json.
TEST_PLATFORM=keenetic_entware
token=fixture-token
bearer=""
printf '#!/bin/sh\necho "$*" >> "$FSR_RUN/d2k.calls"\n' > "$box/opt/etc/init.d/S99d2k"
chmod 755 "$box/opt/etc/init.d/S99d2k"
mkdir "$FSR_RUN/update.lock"
cp "$FSR_CONF" "$box/before"
expect_blocked() {
  cgi POST "$1" "${2:-}"
  expect_failure 409
  jq -e '.code=="updater_busy"' "$box/json" >/dev/null
  [ -d "$FSR_RUN/update.lock" ]
}
for action in d2k_start d2k_stop d2k_restart d2k_clear_found d2k_update_install \
    fsr_update_install usque_update_install smartdns_update_install smartdns \
    set_port set_tg_backend set_transport set_profile presets bulk_add resolve_add \
    preset_delete preset_delete_group d2k_fallback_record return_to_d2k opera_enable \
    opera_toggle opera_region backup log_clear log_verbose rec_ignore warp_auto_failover warp_reconnect; do
  expect_blocked "$action"
done
expect_blocked service_restart '{"service":"d2k"}'
expect_blocked rollback '{"id":"fixture"}'
for module in telegram d2k smartdns; do
  expect_blocked toggle "{\"module\":\"$module\",\"enable\":0}"
done
cmp "$FSR_CONF" "$box/before"
[ ! -e "$FSR_RUN/arm.state" ] && [ ! -e "$FSR_RUN/d2k.calls" ] || exit 1
token="" cgi POST d2k_start
expect_failure 403
cgi GET presets
jq -e '.ok and .lists' "$box/json" >/dev/null
cgi POST check_all_updates
jq -e '.ok and (.items|length)==4' "$box/json" >/dev/null
[ ! -e "$FSR_RUN/d2k.calls" ] && [ -d "$FSR_RUN/update.lock" ] || exit 1

# An expired timer must wait, accept confirmation, and never remove another
# worker's lock. Use a private rollback executable instead of touching services.
mkdir "$box/timer"
cp "$FSR_SCRIPTS/rollback-arm.sh" "$box/timer/"
cat > "$box/timer/rollback.sh" <<'ROLLBACK'
#!/bin/sh
[ -d "$FSR_RUN/update.lock" ] || exit 1
echo "$1" >> "$FSR_RUN/rollbacks"
ROLLBACK
chmod 755 "$box/timer/rollback.sh"
arm_now() { FSR_LIB="$FSR_LIB" sh "$box/timer/rollback-arm.sh" arm "$1" 0; }
pending="$(arm_now first)"
sleep 1
[ -d "$FSR_RUN/update.lock" ] && [ -s "$FSR_RUN/arm.state" ] && [ ! -e "$FSR_RUN/rollbacks" ] || exit 1
cgi POST confirm_net "{\"token\":\"$pending\"}"
jq -e '.ok and .confirmed' "$box/json" >/dev/null
[ ! -e "$FSR_RUN/arm.state" ] && [ -d "$FSR_RUN/update.lock" ] || exit 1
arm_now second >/dev/null
sleep 1
[ -s "$FSR_RUN/arm.state" ] && [ ! -e "$FSR_RUN/rollbacks" ] || exit 1
rmdir "$FSR_RUN/update.lock"
for tick in 1 2 3 4 5; do
  [ ! -e "$FSR_RUN/rollbacks" ] || break
  sleep 1
done
wait_for_update
[ "$(cat "$FSR_RUN/rollbacks")" = second ] && [ ! -e "$FSR_RUN/arm.state" ] || exit 1
echo 'PASS: lock excludes CGI writes and delays only unconfirmed rollbacks'

cp "$box/opt/etc/init.d/S99d2k" "$box/d2k/d2k-update.sh"
chmod 755 "$box/d2k/d2k-update.sh"
# The asynchronous D2K launcher keeps the reservation after the CGI returns.
cat > "$box/opt/etc/init.d/S99d2k" <<'LAUNCHER'
#!/bin/sh
[ "$1" = update-install ] || exit 1
for tick in 1 2 3 4 5; do
  [ -e "$FSR_RUN/hold" ] || break
  sleep 1
done
echo released > "$FSR_RUN/launched"
LAUNCHER
touch "$FSR_RUN/hold"
cgi POST d2k_update_install
jq -e '.ok and .started' "$box/json" >/dev/null
cp "$box/json" "$box/d2k-started"
[ -d "$FSR_RUN/update.lock" ]
cgi POST fsr_update_install
expect_failure 409
jq -e '.code=="updater_busy"' "$box/json" >/dev/null
rm "$FSR_RUN/hold"
wait_for_update
grep -qx released "$FSR_RUN/launched"
cp "$box/d2k-started" "$box/json"
confirm_change
echo 'PASS: shared lock blocks competing updates and network mutations'
printf 'r1\n' > "$box/d2k/release-id"
upd="$box/d2k/state/update.json"
cat > "$upd" <<'UPD'
{"current":"r1","latest":{"release_id":"r2","version":"v2","notes":"<img>"},"busy":"installing","last_ok":false,"last_utc":0,"install_seq":0}
UPD
cgi GET status
jq -e '.d2k | .present and .live==false and .version=="r1" and .update.last_ok==false and
  .update.busy=="installing" and .update.latest.notes=="<img>"' "$box/json" >/dev/null
cgi POST check_all_updates
jq -e '.items[1] | .id=="d2k" and .busy and .latest=="r2" and .update.latest.notes=="<img>"' "$box/json" >/dev/null
cgi POST d2k_update_check
jq -e '.ok and .update.busy=="installing"' "$box/json" >/dev/null
cgi POST usque_update_install
expect_failure 409
jq -e '.code=="updater_busy"' "$box/json" >/dev/null
cgi POST d2k_update_install
jq -e '.ok==false and (.error|length)>0' "$box/json" >/dev/null
[ ! -e "$FSR_RUN/d2k.calls" ]

printf 'broken\n' > "$box/traffic/live.json"
jq '.busy="" | .last_utc=15 | .install_seq=1 | .last_message="<retry>"' "$upd" > "$box/failed"
cp "$box/failed" "$upd"
cgi GET status
jq -e '.d2k | .present and .live==false and .update.last_ok==false and .update.last_message=="<retry>"' "$box/json" >/dev/null
cgi POST check_all_updates
jq -e '.items[1] | .available and (.busy|not) and .update.install_seq==1 and .update.last_message=="<retry>"' "$box/json" >/dev/null
printf '{}\n' > "$box/traffic/live.json"
jq '.current="r2" | .last_ok=true | .install_seq=2 | .latest.notes=["one","two"]' "$box/failed" > "$upd"
cgi GET status
jq -e '.d2k.present and (.d2k.update | .last_ok and .current==.latest.release_id and .latest.notes=="one\ntwo")' "$box/json" >/dev/null
TEST_PLATFORM=openwrt
cgi GET status
jq -e '.d2k.present and .d2k.live and .d2k.update.last_ok' "$box/json" >/dev/null
TEST_PLATFORM=keenetic_entware
printf '{}\n{}\n' > "$upd"
cgi GET status
jq -e '.d2k.present and .d2k.update==null' "$box/json" >/dev/null
[ "$(cat "$FSR_RUN/d2k.calls")" = check ]
echo 'PASS: D2K update status independent of live traffic, busy guard and explicit checks only'

# Inject errors in a private installation. No live router, DNS or HTTP calls.
mv "$FSR_BACKUP" "$box/saved-backups"
touch "$FSR_BACKUP"
cgi POST backup
expect_failure 500
jq -e '.code=="backup_failed" and (has("path")|not)' "$box/json" >/dev/null
rm "$FSR_BACKUP"
mv "$box/saved-backups" "$FSR_BACKUP"
cgi POST backup
backup="$(jq -er 'select(.ok) | .path' "$box/json")"
[ -s "$backup/fsr.conf" ] && [ -s "$backup/manifest" ] || exit 1
cp "$FSR_CONF" "$box/before"
cat >> "$FSR_LIB" <<'ERRORS'
if [ -e "$FSR_RUN/write-error" ]; then fsr_set_conf() { return 1; }; fi
if [ -e "$FSR_RUN/probe-test" ]; then
  nslookup() { printf 'Name: example.com\nAddress: 192.0.2.11\n'; }
  ip() { [ "$*" = "link show usque0" ]; }
  curl() {
    case "$*" in
      *"--proto =http,https --proto-redir =http,https "*"https://example.com")
        echo guarded >> "$FSR_RUN/site-probes"; printf '200 0.1 1024' ;;
      *) return 1 ;;
    esac
  }
fi
ERRORS
touch "$FSR_RUN/write-error"
for request in 'toggle {"module":"telegram","enable":0}' 'toggle {"module":"d2k","enable":0}' \
    'set_profile {"profile":"lite"}' 'log_verbose {"enable":1}' 'd2k_start {}'; do
  cgi POST "${request%% *}" "${request#* }"
  jq -e '.ok==false and .error=="Cannot save FSR settings"' "$box/json" >/dev/null
  if [ -e "$FSR_RUN/arm.state" ]; then close_failed_change; fi
  cmp "$FSR_CONF" "$box/before"
done
rm "$FSR_RUN/write-error"
touch "$FSR_RUN/probe-test"
cgi POST probe_site '{"domain":"http://example.com"}'
[ "$(wc -l < "$FSR_RUN/site-probes")" -eq 2 ]
cgi POST probe_site '{"domain":"file:///etc/passwd"}'
jq -e '.ok==false' "$box/json" >/dev/null
[ "$(wc -l < "$FSR_RUN/site-probes")" -eq 2 ]
rm "$FSR_RUN/probe-test"
echo 'PASS: manual CGI backup, write failures and HTTP(S)-only site probes'

# Exercise the complete selfcheck JSON path with private cache and no network.
TEST_PLATFORM=openwrt
printf 'MOD_TELEGRAM="1"\nTG_BACKEND="usque"\n' > "$FSR_CONF"
cat >> "$FSR_LIB" <<'CHECKS'
ip() { [ "$*" = 'rule show' ] && cat "$FSR_RUN/rules"; }
nslookup() { return 1; }
nft() { return 1; }
CHECKS
sed 's|/tmp/fsr-last-selfcheck|$FSR_RUN/last-selfcheck|g' "$FSR_SCRIPTS/selfcheck.sh" > "$box/check.sh"
echo '15100: other' > "$FSR_RUN/rules"
FSR_LIB="$FSR_LIB" sh "$box/check.sh" --json > "$box/check.json"
jq -e '.checks[] | select(.id=="telegram") | .status=="warn" and (.detail|contains("1510"))' "$box/check.json" >/dev/null
printf '1510: one\n1511: other\n1510: two\n' > "$FSR_RUN/rules"
FSR_LIB="$FSR_LIB" sh "$box/check.sh" --json > "$box/check.json"
jq -e '.checks[] | select(.id=="telegram") | .status=="ok" and (.detail|startswith("2 "))' "$box/check.json" >/dev/null
echo 'PASS: selfcheck handles zero or multiple Telegram rules with priority 1510'
