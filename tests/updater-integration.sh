#!/bin/sh
# Sourced by linux-netns.sh after the network tests. Only modify private copies.
[ "$$" = 1 ] && [ "$FSR_SCRIPTS" = "$box/share/scripts" ] &&
  [ "$FSR_RUN" = "$box/run" ] && [ "$TEST_PLATFORM" = openwrt ] || exit 1
echo "Testing the updater CGI against offline release fixtures"
export releases="$box/releases"
mkdir -p "$releases" "$FSR_SHARE/bin" "$FSR_USQUE_DIR"
cat >> "$FSR_LIB" <<'MOCKS'
FSR_INIT="$FSR_RUN/init"
fsr_detect_arch() { echo arm64; }
curl() {
  output="" limit=""
  while [ "$#" -gt 1 ]; do
    case "$1" in
      -m) limit="$2"; shift ;;
      -o) output="$2"; shift ;;
    esac
    shift
  done
  case "$1" in
    https://api.github.com/repos/Dens777666555/fsr/releases/latest)
      [ "$limit" = 5 ] && cat "$releases/fsr.json" ;;
    https://api.github.com/repos/Diniboy1123/usque/releases/latest)
      [ "$limit" = 5 ] && cat "$releases/usque.json" ;;
    https://github.com/Dens777666555/fsr/releases/download/v9.0.0/*|\
    https://github.com/Diniboy1123/usque/releases/download/v2.0.0/*)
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
    "upgrade smartdns") [ -s "$FSR_RUN/arm.state" ] ;;
    *) return 1 ;;
  esac
}
MOCKS
cat > "$FSR_RUN/init" <<'INIT'
#!/bin/sh
[ "$1" = restart_tunnel ] || exit 1
[ -e "$releases/restart-failure" ] || exit 0
rm "$releases/restart-failure"
exit 1
INIT
printf '{}\n' > "$FSR_USQUE_DIR/config.json"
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
[ "$1" = --adopt ] && [ "$FSR_SELF_UPDATE" = 1 ] && [ -d "$FSR_RUN/updater.lock" ] || exit 1
echo done > "$FSR_RUN/installed"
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
cgi POST fsr_update_install
grep -q '^Status: 202 ' "$box/response"
jq -e '.ok and .started and .armed' "$box/json" >/dev/null
[ -d "$FSR_RUN/updater.lock" ]
confirm_update FSR
for delay in 1 2 3 4 5; do [ -d "$FSR_RUN/updater.lock" ] || break; sleep 1; done
[ -f "$FSR_RUN/installed" ] && [ ! -e "$FSR_RUN/updater.lock" ] || exit 1
echo 'PASS: CGI tokens, version checks, SHA-256, TAR validation and background FSR installation'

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

# Use a standalone process. Some CI images ship sleep as a multicall binary
# that will not start with an argv[0] of smartdns.
cc -x c -o "$box/smartdns" - <<'STANDIN'
#include <unistd.h>
int main(void) { alarm(30); pause(); return 0; }
STANDIN
"$box/smartdns" -c "$box/system.conf" -p "$box/system.pid" &
other_dns=$!
sleep 1
# A stale FSR PID must not be enough to signal a running foreign instance.
echo "$other_dns" > "$FSR_RUN/smartdns.pid"
"$FSR_SCRIPTS/smartdns-sync.sh" stop
kill -0 "$other_dns"
: > "$FSR_RUN/opkg.calls"
cgi POST smartdns_update_install
expect_failure 409
jq -e '.code=="foreign_dns"' "$box/json" >/dev/null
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
for mode in external local; do
  : > "$FSR_RUN/opkg.calls"
  printf 'SMARTDNS_MODE="%s"\nMOD_SMARTDNS="1"\n' "$mode" > "$FSR_CONF"
  cgi POST smartdns_update_install
  confirm_update SmartDNS
  [ "$(cat "$FSR_RUN/opkg.calls")" = "$(printf 'status smartdns\nupdate\nupgrade smartdns')" ]
  if [ "$mode" = external ]; then [ ! -e "$FSR_RUN/sync.calls" ]; fi
done
[ "$(cat "$FSR_RUN/sync.calls")" = apply ]

[ -z "$(find "$FSR_RUN" "$FSR_SHARE/bin" -name 'update.*' -o -name '*.update.*' -o -name updater.lock)" ]
echo 'PASS: SmartDNS package and service isolation, stale PID and failed opkg index'

# Use private D2K state and a recording stub. A restart may temporarily remove live.json.
TEST_PLATFORM=keenetic_entware
token=fixture-token
bearer=""
mkdir -p "$box/d2k/state" "$box/traffic"
sed "s|/opt/d2k/|$box/d2k/|g;s|/tmp/d2k/|$box/traffic/|g;s|/opt/etc/init.d/S99d2k|$box/fake-init|g" \
  "$ROOT/www/cgi-bin/api.cgi" > "$FSR_WWW/cgi-bin/api.cgi"
printf '#!/bin/sh\necho "$*" >> "$FSR_RUN/d2k.calls"\n' > "$box/d2k/d2k-update.sh"
cp "$box/d2k/d2k-update.sh" "$box/fake-init"
chmod 755 "$box/d2k/d2k-update.sh" "$box/fake-init" "$FSR_WWW/cgi-bin/api.cgi"
printf 'r1\n' > "$box/d2k/release-id"
upd="$box/d2k/state/update.json"
cat > "$upd" <<'UPD'
{"current":"r1","latest":{"release_id":"r2","version":"v2","notes":"<img>"},"busy":"installing","last_ok":false,"last_utc":0,"install_seq":0}
UPD
cgi GET status
jq -e '.d2k | .present==false and .version=="r1" and .update.last_ok==false and
  .update.busy=="installing" and .update.latest.notes=="<img>"' "$box/json" >/dev/null
cgi POST check_all_updates
jq -e '.items[1] | .id=="d2k" and .busy and .latest=="r2" and .update.latest.notes=="<img>"' "$box/json" >/dev/null
cgi POST d2k_update_check
jq -e '.ok and .update.busy=="installing"' "$box/json" >/dev/null
cgi POST d2k_update_install
jq -e '.ok==false and (.error|length)>0' "$box/json" >/dev/null
[ ! -e "$FSR_RUN/d2k.calls" ]

printf 'broken\n' > "$box/traffic/live.json"
jq '.busy="" | .last_utc=15 | .install_seq=1 | .last_message="<retry>"' "$upd" > "$box/failed"
cp "$box/failed" "$upd"
cgi GET status
jq -e '.d2k | .present==false and .update.last_ok==false and .update.last_message=="<retry>"' "$box/json" >/dev/null
cgi POST check_all_updates
jq -e '.items[1] | .available and (.busy|not) and .update.install_seq==1 and .update.last_message=="<retry>"' "$box/json" >/dev/null
printf '{}\n' > "$box/traffic/live.json"
jq '.current="r2" | .last_ok=true | .install_seq=2 | .latest.notes=["one","two"]' "$box/failed" > "$upd"
cgi GET status
jq -e '.d2k.present and (.d2k.update | .last_ok and .current==.latest.release_id and .latest.notes=="one\ntwo")' "$box/json" >/dev/null
TEST_PLATFORM=openwrt
cgi GET status
jq -e '.d2k.present==false and .d2k.update==null' "$box/json" >/dev/null
TEST_PLATFORM=keenetic_entware
printf '{}\n{}\n' > "$upd"
cgi GET status
jq -e '.d2k.present and .d2k.update==null' "$box/json" >/dev/null
[ "$(cat "$FSR_RUN/d2k.calls")" = check ]
echo 'PASS: D2K update status independent of live traffic, busy guard and explicit checks only'
