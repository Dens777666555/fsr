# FSR v0.7.8 — Free Smart Router

<p align="center">
  <a href="README.md">Русский</a> ·
  <strong>English</strong> ·
  <a href="README.zh.md">简体中文</a> ·
  <a href="README.ar.md">العربية</a> ·
  <a href="README.fa.md">فارسی</a>
</p>

A local dashboard for **Keenetic / Netcraze with Entware** and **OpenWrt**. Manage routes, test sites and restore settings from a computer or phone. The interface runs on your router with no VPS, subscription or external assets.

The panel needs no Python and uses about **2 MB of RAM**, excluding services. On a clean router, FSR installs D2K automatically. OpenWrt support is experimental. Routers with 128/256 MB still need field testing.

| Dark mode | Light mode · winter globe |
| --- | --- |
| ![Dark mode](docs/screenshots/autopilot-dark.png) | ![Light mode · winter globe](docs/screenshots/autopilot-light.png) |

Chrome screenshots use sample data. [Expert · D2K engine](docs/screenshots/expert-d2k.png) · [Network health 12/15](docs/screenshots/health-issues.png) · [Mobile](docs/screenshots/autopilot-mobile.png) · [العربية](docs/screenshots/desktop-ar.png) · [فارسی](docs/screenshots/desktop-fa.png) · [فارسی · موبایل](docs/screenshots/mobile-fa.png)

**Service RAM** in the sidebar updates with router status. On a phone, open Modules. The longest bar marks the service using the most memory. D2K and Opera each combine their processes. Telegram over WARP counts only toward WARP. The `VmRSS` sum can count shared pages more than once.

The browser scrolls the **Router** charts smoothly between status updates. CPU, RAM and temperature turn amber at 70%, 75% and 68 °C, then red at 85%, 88% and 78 °C respectively. Animation stops in hidden tabs and when reduced motion is enabled. Compare sample readings under normal load ([dark](docs/screenshots/router-normal-dark.png), [light](docs/screenshots/router-normal-light.png)) and high load ([dark](docs/screenshots/router-high-dark.png), [light](docs/screenshots/router-high-light.png)).

Before entering Expert, review the warning. The default is **Stay in Autopilot**. The panel remembers your choice in this browser only if you check the box and proceed. Chrome screenshots with sample data in [dark](docs/screenshots/expert-warning-dark.png) and [light](docs/screenshots/expert-warning-light.png) themes.

On screens narrower than 1024 px, the [five Expert tabs](docs/screenshots/expert-mobile.png) stay just below the mode switch. Swipe horizontally to see more tabs.

[Overview](docs/screenshots/foreign-overview.png) · [Foreign exit](docs/screenshots/foreign-exit.png) · [Brawl Stars check](docs/screenshots/geo-service.png) · [Single URL](docs/screenshots/geo-single.png) · [Mobile RTL](docs/screenshots/foreign-rtl.png)

## What FSR adds to D2K and SmartDNS

- **D2K ↔ WARP.** If D2K cannot find a working plan for a site, send it through free Cloudflare WARP MASQUE in one click. Switch it back to D2K just as easily.
- **Tunnel recovery.** The WARP picker probes 54 address and port pairs. It supports SNI masking, H3 and H2. Fail-Open restores the direct route if the tunnel fails.
- **Custom WARP donor.** In advanced settings, load a WireGuard file or enter a UDP-capable SOCKS5 proxy. Check the actual exit country before switching.
- **Foreign exit.** Choose Europe (NL), United States (US) or Asia (SG) and turn on Opera over WARP. By default Opera handles listed sites while YouTube, IPTV and Telegram keep UDP and QUIC on WARP.
- **Test a site.** Enter a domain or pick one of [13 games and services](docs/screenshots/probe-menu.png). Compare DNS, direct access with D2K and WARP in a single table. An active `opera0` adds an Opera column.
- **SmartDNS alongside AdGuard Home.** Run an isolated resolver, switch AI, DoH and games on or off and compare response times for six providers.
- **Home devices.** Bypass the tunnel for a TV or laptop from the live device list. Protected changes roll back after 60 seconds if the browser cannot confirm connectivity.
- **Live flows.** Waves leave the sphere for active states. In winter, tap or swipe the globe to stir up the snow. Move the pointer or drag a finger to tilt it.

## Quick install

Connect to the router over SSH (`root`) and run one command — `get.sh` updates packages, downloads `fsr-v0.7.8.tar.gz`, verifies `SHA256SUMS`, detects model/CPU/RAM and installs **D2K → SmartDNS → WARP → FSR panel** (or updates an existing FSR without losing settings):

```sh
sh -c "$(curl -fsSL https://raw.githubusercontent.com/Dens777666555/fsr/main/get.sh)"
```

If `curl` is not installed yet, use `wget`:

```sh
sh -c "$(wget -qO- https://raw.githubusercontent.com/Dens777666555/fsr/main/get.sh)"
```

Open **`http://192.168.1.1:8095`** with your router's LAN IP. **The panel has no password. Restrict access to your trusted LAN.**

On OpenWrt with LuCI, open **Services → FSR**. HTTP sessions show the panel inside LuCI. In an HTTPS session, use the button to open the HTTP panel in a separate tab. The link follows the port in `fsr.conf`. Uninstalling FSR removes its menu entry. If the panel is down, start or restart the service here using your existing LuCI permissions.

<details>
<summary><strong>If GitHub is unavailable on the router (manual / offline install)</strong></summary>

Back up your router. Once v0.7.8 is published, download `fsr-v0.7.8.tar.gz` and `SHA256SUMS` from the same [release](https://github.com/Dens777666555/fsr/releases). In the download directory, run the commands for your platform using your router IP and SSH port.

### Keenetic / Netcraze · Entware

Install Entware first and enable root SSH access. The example uses port `222`.

```sh
scp -O -P 222 fsr-v0.7.8.tar.gz SHA256SUMS root@192.168.1.1:/tmp/
ssh -p 222 root@192.168.1.1
```

### OpenWrt 22.03–25.12

Versions 22.03, 23.05 and 24.10 use `opkg`, 25.12 uses `apk`. Requires `procd` and `fw4` with `nft`. For an external `usque0`, pass `--adopt` to both installer commands.

```sh
scp -O fsr-v0.7.8.tar.gz SHA256SUMS root@192.168.1.1:/tmp/
ssh root@192.168.1.1
```

### On the router over SSH

Verify the checksum and review the installation plan. Stop on error. Use a fresh directory for each extraction.

```sh
cd /tmp && sha256sum -c SHA256SUMS &&
mkdir -m 700 fsr-0.7.8 && tar -xzf fsr-v0.7.8.tar.gz -C fsr-0.7.8 &&
cd fsr-0.7.8 && sh install.sh --dry-run
```

After a successful check, run `sh install.sh` in this directory. Open `http://192.168.1.1:8095` with your router’s LAN address. **The panel has no password. Restrict access to your trusted LAN.**

</details>

On a clean router, `sh install.sh` runs five stages. It first reports the model, CPU, memory, free disk space and resource profile. It then installs D2K, SmartDNS, WARP and the panel in that order. Use `--dry-run` to preview the plan without writing files. Setup stops if `/opt` or the OpenWrt target (`/overlay` or `/`) has less than 20 MiB free. Unpacking D2K requires extra space, including in `/tmp`.

FSR compares the D2K archive’s SHA-256 with the project’s `latest.json`. If the download fails, the architecture is unsupported or verification fails, setup warns you and continues without D2K. Use `sh install.sh --skip-d2k` to skip the download. FSR keeps existing D2K installations and external DNS settings. Use `--adopt` for an externally managed tunnel.

## Reference

<details>
<summary><strong>Reading the overview</strong></summary>

**Routing groups.** Counts refer to list entries. Bars compare each list with the largest. A tunnel route requires an active tunnel and FSR rules found in both the ledger and the system. A fraction such as `3/5` indicates partial coverage. Telegram can use a separate `d2ktg` process. The custom row also shows excluded devices. Use `+` to add entries or select the card to manage routes.

**Network health.** The score covers all 15 checks. Five rows summarize WARP and YouTube, direct WAN, DNS, D2K and Telegram. Select the card for the latest report or Self-check to run a new test. After changes to modules, SNI, endpoints, Opera or D2K, the panel waits 3.5 seconds after the last successful edit. Overlapping checks share a request.

**Tunnel and DNS.** Rates and total bytes received and sent belong to the active interface since it came up. A dash means no data. DNS status comes from the latest check. AI, DoH and game badges reflect local mode. Read the backup label to distinguish standby from a live tunnel.

Choose Light, Auto or Dark in the header. Auto follows your system. The panel supports Russian, English, Simplified Chinese, Arabic and Persian.

[5 families and 4 boxes](docs/screenshots/small-catalog.png)

</details>

<details>
<summary><strong>D2K engine, live flows and devices</strong></summary>

![Expert · D2K engine](docs/screenshots/expert-d2k.png)

D2K finds a direct connection plan for regular sites. Live searches show the stage, time, attempts and probes. Check for updates, restart the engine, clear plans, stop or start D2K here. Its scheduled nightly updates remain enabled as configured.

Open [WARP recommendations](docs/screenshots/warp-recommendations.png) in Autopilot. It lists searches running for at least one minute, targets with five or more attempts and groups without a working plan. Test one site or the whole list before moving it. A bulk move asks for confirmation. Hidden domains and entries already added to WARP are excluded.

Open the family and TSPU box summary to reach **Expert → D2K engine**. All / QUIC / TLS filters apply to both grids. The domain and IP search is shared with the flow list. A mixed box counts for each protocol and once in the total. Select a crystal for its targets or expand a box to see bindings.

The globe shows incoming speed and the target count from `flow_health`. Its six rays indicate exchange, incoming, stalls, idle, missing data and unassessed flows. States can overlap. Open All flows to search the 15 busiest entries and sort by speed, volume or name. Select a domain or type one and use the globe icon to test it. The summary still covers all targets.

In [winter mode](docs/screenshots/live-waves.png), the [snowman](docs/screenshots/winter-d2k.png) throws snowballs at the current yellow D2K step. Completed steps turn green. Snow settles in under five seconds. Waves pause in background tabs. The system’s reduced motion preference disables animation.

On each step change the snowman immediately aims at the new segment’s center. The snowball breaks into five ice chips on impact. [Dark theme](docs/screenshots/winter-d2k-dark.png) · [Light theme](docs/screenshots/winter-d2k-light.png)

Snow globe close-ups · [Dark](docs/screenshots/snow-globe-dark.png) · [Light](docs/screenshots/snow-globe-light.png) · [After a shake](docs/screenshots/snow-globe-shake.png)

Groups and routes contains D2K recommendations, temporary WARP routes, a report for the D2K author, return to D2K and LAN names and IPs. Keep individual devices on the direct link. The browser saves the theme and winter override. Winter defaults to December 15 through January 15 by local date. Reduced motion disables animation.

[Groups and routes](docs/screenshots/expert-groups.png)

</details>

<details>
<summary><strong>SmartDNS, AdGuard Home and site tests</strong></summary>

Choose system, external or local DNS in **Expert → DNS / SmartDNS**. FSR detects external DNS and leaves AdGuard Home under its owner's control. Local SmartDNS uses a separate configuration and listens on `127.0.0.1:5354` and the LAN interface’s IPv4 address. FSR leaves `/opt/etc/smartdns` and `S38smartdns` intact. Once a DNS query succeeds, FSR redirects ordinary LAN requests on UDP and TCP port 53 through `FSR_DNS` on Keenetic or `inet fsr_dns` on OpenWrt. Clients in `exclude_clients.list` skip this redirect. On OpenWrt, dnsmasq itself also uses local SmartDNS, so excluded clients that choose the router as their resolver share that upstream.

The watchdog pauses two seconds between probes. If the process exits or stops answering, FSR removes the redirect and restores the previous resolver. A successful probe reactivates it. Disabling SmartDNS, switching modes, rolling back or uninstalling also removes the rules. Turn off custom Secure DNS (DoH) in your browser or phone to use the router’s DNS.

If another service owns port `5354`, FSR switches to `external` mode and leaves that process and its configuration alone. For its own SmartDNS, self-check requests the A record for `example.com` from `127.0.0.1:5354`. An open socket without a DNS answer triggers a warning.

The overview controls local AI groups (ChatGPT, Gemini, Claude), DoH, games and media. The provider test measures response times for six DoH services from the router. The fastest HTTP 200 is green and a check mark identifies your choice. Testing keeps your selection. Self-check verifies the local SmartDNS process, socket and DNS response, or name resolution in other modes.

With DoH enabled, SmartDNS sends regular lookups to Cloudflare and AdGuard over HTTPS and to Yandex over TLS. The AI group keeps its selected provider.

SmartDNS sends AI queries only to the selected DoH provider and skips IP latency checks. This keeps another resolver from overriding a proxy address for `claude.ai`. If the provider is unavailable, select another one manually. The AI group also includes `claude.com`, `antigravity.google`, `cloudcode-pa.googleapis.com` and `daily-cloudcode-pa.googleapis.com`.

Check a site compares direct access, WARP and Opera. It tries the local FSR proxy first for Opera, then `opera0` if there is no response. Matching 400, 401, 404 or 405 responses across all three paths without a country restriction indicate a responding API. Matching 403 responses without a country restriction indicate possible site protection (WAF). HTTP 5xx indicates a server error. Hitting the 512 KB download limit (`rc=63`) with HTTP 200, 206, 301 or 302 does not indicate a broken connection. [Sample YouTube check](docs/screenshots/probe-youtube.png).

If the direct path fails and WARP works, choose **Add to WARP** or open the [D2K report draft](docs/screenshots/probe-d2k-report.png). Review the domains before sharing. FSR never submits the report automatically.

The [single-site draft](docs/screenshots/d2k-single.png) contains only that domain, its connection results and its recorded cases. Switch to the [full report](docs/screenshots/d2k-all.png) to see all saved cases. During DNS failures, [Opera status](docs/screenshots/opera-dns-cache.png) shows the time of the last successful reply for cached addresses. For multiple affected domains it shows the oldest such time in your browser’s time zone. The indicator clears when DNS recovers.

Opening a draft reads up to 64 KiB from the end of each log, `d2kc.log` and `d2kd.log`. The [excerpt](docs/screenshots/d2k-log-report.png) contains up to 24 entries for the selected domain and related searches, or up to 28 entries for problematic searches across all domains. FSR limits it to 3.5 KiB and masks IP and MAC addresses and recognized secrets. Review the draft before sharing. If the link is too long, copy the Markdown and paste it into GitHub. The screenshot uses an anonymized sample from [D2K issue 90](https://github.com/necronicle/d2k/issues/90).

For [CS2/FACEIT](docs/screenshots/probe-cs2.png), [Fortnite](docs/screenshots/probe-fortnite.png), [Brawl Stars](docs/screenshots/probe-brawl-stars.png) and Roblox, the router checks 3–4 web endpoints. One button routes the group through WARP if needed. FSR verifies routes for known IPv4 addresses and excludes third-party CDNs. Games assign match servers at runtime. UDP needs **WARP H3** or **AWG**. Opera carries TCP only. A web check cannot verify a live match. [Persian view](docs/screenshots/probe-fa.png).

Brawl Stars also checks `https://store.supercell.com/brawlstars`. The Europe action appears only when both direct and WARP return 403, 451 or time out, and Opera returns 200, 206, 301 or 302 without a region block. It enables `geo` over WARP, selects Europe for the entire list and adds only the affected domains. Other WARP groups keep their routes.

[DNS and SmartDNS](docs/screenshots/expert-dns.png)

</details>

<details>
<summary><strong>OpenWrt, paths and services</strong></summary>

The installer checks the LAN IPv4 address, finds a free table in 190–199 and installs missing packages. `/etc/openwrt_release` takes precedence over Entware. OpenWrt prefers `apk` when both managers exist. Keenetic and Netcraze use `opkg`. OpenWrt keeps the WARP profile in `/etc/fsr/usque` and the binary in `/usr/share/fsr/bin`. For registration problems check `/tmp/fsr-run/usque-reg.log` and run `/etc/init.d/fsr restart` once registered.

| Purpose | Keenetic / Entware | OpenWrt |
| --- | --- | --- |
| Settings | `/opt/etc/fsr` | `/etc/fsr` |
| Panel files | `/opt/share/fsr` | `/usr/share/fsr` |
| Command | `/opt/bin/fsr` | `/usr/bin/fsr` |
| LAN | `br0` · `ndmc` | `network.lan.device` / `br-lan` · DHCP · `ip neigh` |
| Service | `S96fsr` · lighttpd | `/etc/init.d/fsr` · uhttpd |

FSR leaves LuCI and fw4 settings intact. In local mode it saves the first dnsmasq instance’s `server` and `noresolv` in `/etc/fsr/dnsmasq.before-lan` before temporarily switching its upstream. Its dedicated `inet fsr_masque` table handles IPv4, MSS and NAT. Inspect it with `nft list table inet fsr_masque`. Allow LAN forwarding to the tunnel and established replies in fw4. Another base chain can still drop a packet.

FSR detects D2K by `/opt/d2k/`, `/tmp/d2k/live.json` or `/etc/init.d/d2k`. The live file alone allows monitoring. Commands require an executable init script. The OpenWrt bridge forwards them to `S99d2k`. Owner settings, Telegram via `d2ktg` and native updates are preserved.

For an externally managed tunnel, use `sh install.sh --adopt`. That choice persists across reinstallation. Run `fsr sync` when it connects and `/usr/share/fsr/scripts/routes-sync.sh down usque0` when it disconnects. Restart the external service through its owner.

On Entware, `api.cgi` sets the API security headers. The panel can start lighttpd without `mod_setenv`. See [SECURITY.md](SECURITY.md) for LAN access limits and protection against forged requests.

[OpenWrt 25.12](https://lists.openwrt.org/pipermail/openwrt-announce/2026-March/000081.html) · [nftables](https://netfilter.org/projects/nftables/manpage.html)

</details>

<details>
<summary><strong>WARP MASQUE, endpoint selection, SNI and Fail-Open</strong></summary>

The WARP switch controls YouTube, IPTV and custom subnets. Choose the tunnel or D2K separately for Telegram. **Expert → Transport and limits** offers H3, H2 and automatic mode. A healthy tunnel requires a process, interface, rules, incoming bytes or exit data and no recent watchdog failures. Missing rules or confirmation trigger a warning. A stopped process or interface means the link is down.

**AWG fallback.** For a tunnel managed by FSR, open **Expert → Transport and limits** and choose **AWG fallback**. If `warp-cli` is missing, confirm the download with SHA-256 verification. Older clients need a build with `-awg` support. FSR leaves existing executables intact. On first use, the client registers a free WARP key with Cloudflare and saves a separate `awg.json` with permissions `0600`. Read the [Cloudflare terms](https://www.cloudflare.com/application/terms/) before enabling it.

AWG uses WireGuard over UDP. FSR runs one tunnel client at a time, reusing `usque0` and its route table. The client checks up to 20 address and port pairs. Keep the tab open until confirmation. If verification fails, rollback triggers within 60 seconds. Try H2 if UDP is blocked. Home shows the actual transport. Switch back to MASQUE to set SNI or select a node. Donor-based country selection requires H3.

[Transport · dark](docs/screenshots/awg-transport-dark.png) · [Transport · light](docs/screenshots/awg-transport-light.png) · [Home · dark](docs/screenshots/awg-home-dark.png) · [Home · light](docs/screenshots/awg-home-light.png)

The exit country (`loc`) and Cloudflare location (`colo`) come from `/cdn-cgi/trace` over the tunnel. `$FSR_RUN/usque-loc` caches the time, interface identifier and codes. Self-check and the watchdog can refresh it early.

**Endpoint selection.** Probes cover nine addresses including `162.159.199.1` and `162.159.199.2`, and six ports — `443`, `8443`, `4443`, `500`, `1701`, `4500`. H3 uses HTTP/3-capable `curl` or a QUIC reply via `nc -u` or `socat` with `hexdump` or compatible `od`. Entware users can install these tools manually. H2 needs HTTP/2-capable `curl` and TCP 443. A probe response alone cannot confirm the tunnel works.

On Entware — `opkg install netcat` / `opkg install socat`.

Apply within five minutes. FSR stores `USQUE_ENDPOINT` and `USQUE_PORT`, creates a private working copy of the profile and restarts its own usque. With `--adopt` the owner manages the external tunnel.

**SNI.** Select `www.google.com`, `ya.ru`, `vk.com` or enter a lowercase domain without scheme, path or port. Applying stores `USQUE_SNI` and restarts the managed tunnel. Selection uses that TLS name against the Cloudflare addresses. Probe again after a name change. Active SNI comes from the running process when identifiable.

Default clears the manual and temporary names. The initial SNI is `consumer-masque.cloudflareclient.com`. Every two consecutive failures the watchdog rotates through `www.google.com`, `ya.ru` and the default, retaining a working name in `$FSR_RUN/usque-sni` until changed or reset.

Two consecutive failures remove the FSR WARP routes. If configured, `opera0` takes over. In auto mode managed WARP alternates H3 and H2. H2 uses the profile address on TCP 443 and H3 reuses the chosen UDP port. Further endpoint searches run at most once every 15 minutes. The temporary choice lives in `$FSR_RUN`. The watchdog verifies connectivity and restores routes before clearing Fail-Open.

[Cloudflare MASQUE](https://developers.cloudflare.com/cloudflare-one/team-and-resources/devices/cloudflare-one-client/deployment/firewall/#masque)

</details>

<details>
<summary><strong>Expert → Transport and limits → Custom WARP donor</strong></summary>

By default, `usque` uses the nearest endpoint. For an FSR-managed tunnel, click **Install warp-cli** to enable country selection. This optional download requires a published FSR release with a binary for your architecture and its SHA-256 checksum. External tunnels added with `--adopt` remain under their owner's control.

1. For **WireGuard**, select a local `.conf` file of up to 15,000 bytes or paste its contents. Use a single peer with IPv4.
2. For **SOCKS5**, enter `IPv4:port` for a server supporting UDP ASSOCIATE. Username and password are optional.
3. **Test exit** shows the country (`loc`) and data center (`colo`) without changing routes. **Apply to tunnel** takes a checkpoint. If the panel does not confirm connectivity within 60 seconds, FSR restores the previous settings.

Country selection requires HTTP/3 over UDP. Each attempt can use the temporary server for up to 15 seconds. It disconnects as soon as QUIC migrates. Traffic then goes directly through Cloudflare WARP. Throughput and available countries depend on the network. **WARP MASQUE** shows the active exit. On failure, FSR returns to ordinary `usque` or uses `opera0` if selected and Opera automatic fallback is enabled.

The panel reads the file locally and sends it to the router only when you test or apply it. Collapsing the donor settings clears sensitive inputs. Previously saved connection methods stay in effect. [CLI reference](tools/warp-cli/README.md).

Enter secrets only over a trusted connection. SOCKS5 sends the password to the proxy in plain text. Applying saves your profile and credentials in separate `0600` files and private checkpoints. Switch to another mode before deleting saved settings.

[Dark](docs/screenshots/country-dark.png) · [Light](docs/screenshots/country-light.png) · [Phone](docs/screenshots/country-mobile.png) · [Right to left](docs/screenshots/country-rtl.png)

</details>

<details>
<summary><strong>Foreign exit using Opera over WARP</strong></summary>

Go to **Expert → Transport and limits → Foreign exit** and select **Install in one click**. Normal setup skips the download. FSR checks size, ELF header and any published SHA-256 for `arm64`, `armv7`, `mipsle` and `mips` and warns if no hash is available. Entware uses `/opt/sbin/opera-proxy` and OpenWrt uses `/usr/bin/opera-proxy`. A manual `/opt/bin/opera-proxy` is supported. Existing binaries are kept.

Choose a region and turn on the switch. NL, US and SG are typical locations. Opera assigns the actual address. When supported, `-server-selection first` picks the first node without a speed test. Older binaries start without this flag. With the default `OPERA_VIA_WARP=1`, service traffic to the Opera subnets and the selected IPv4 uses `usque0`. Set it to `0` for a direct connection.

Europe (NL) is the most stable region. US and Asia availability depends on Opera’s servers. Before switching away from a working region, FSR checks the new one on `127.0.0.1:18081`. If the check fails, the existing tunnel stays up.

- **Region-blocked sites only** (`OPERA_SCOPE=geo`) routes domains in `presets/geo_exit.list` through `opera0`. It starts empty. Under **Expert → Groups → List editor**, add or remove up to 32 domain names, one per line without paths. Backup and rollback include the list. The domain count in the Opera card opens this editor. FSR caches up to eight public IPv4 addresses per name. If DNS takes longer than three seconds or returns no addresses, FSR keeps the last good IPs until the next successful reply or removal of the domain. While this mode is active, the watchdog checks addresses every minute and updates routes when they change. Sites sharing a CDN address can share a route. A different DNS answer can miss the route.
- **All bypass groups** (`OPERA_SCOPE=all`) moves the bypass groups and the list to `opera0`. LAN exclusions still apply. Opera carries TCP only. QUIC and UDP IPTV are unavailable on that path.
- **When WARP fails**, an enabled Opera connects directly and temporarily handles all groups. Recovery restores the selected scope. `OPERA_AUTO_FALLBACK=1` allows the watchdog to start Opera even with the manual switch off. That instance stops on recovery. Both switches default to off.

Setup tries to install `hev-socks5-tunnel` through `opkg` or `apk`. Transparent mode requires `-socks-mode` support and a working TUN. On Entware FSR disables autostart only for the newly installed sample `S99hev-socks5-tunnel`. Existing services stay under owner control.

In `--adopt` mode FSR leaves the external `usque` process alone. Without TUN, HEV or SOCKS5, configure `http://127.0.0.1:18080` in a router application for local HTTP proxy access. LAN clients stay on their original routes.

**If startup fails**, read the step and error in the Opera card. Try another region after a 12-second endpoint timeout or API error 801. For a busy port check `127.0.0.1:18080`. For an interface failure check HEV and TUN. FSR tries to restore the previous region after a failed switch. The error identifies the attempted region.

Self-check offers installation or activation when WARP or YouTube fails or a warning shows zero rules. Installation and activation are separate. For managed usque you can also start endpoint selection, then apply the result explicitly.

`action=status` reports `active_tunnel` (`usque0`, `opera0` or `none`), plus `tun_installed`, `tun_up`, `tun_iface` and `mode` under `opera`. The region indicates the selected proxy region. Check `opera.last_reason`, `opera.last_region` and `opera.log_tail`. The private `$FSR_RUN/opera-last.log` keeps up to 30 sanitized events. The panel displays the last eight.

In `geo` mode `active_tunnel` stays `usque0`. Under `opera`, `scope` and `effective_scope` report requested and actual scope, `via_warp` and `routes_ready` reflect live routing, and `geo_count` and `geo_routed` count listed and routed domains.

[Opera Proxy](https://github.com/Alexey71/opera-proxy/releases/latest) · [SOCKS5](https://github.com/Alexey71/opera-proxy/blob/v1.33.0/handler/socks.go)

</details>

<details>
<summary><strong>Installing from Git, upgrading over SSH and usque ownership</strong></summary>

Once the v0.7.8 tag exists, Entware users can fetch the sources via Git instead of the archive. Allow space in `/tmp` and use a fresh directory. If you have the source tree, run `sh install.sh --dry-run` at its root.

```sh
opkg update && opkg install git-http ca-bundle &&
git clone --depth 1 --branch v0.7.8 https://github.com/Dens777666555/fsr.git /tmp/fsr-0.7.8 &&
cd /tmp/fsr-0.7.8 && sh install.sh --dry-run
```

`--dry-run` checks for port and table conflicts in 190–199 using `ip route` and `ip rule` before writing files. Normal setup downloads usque over HTTPS and verifies SHA-256. Pin a tag with `USQUE_VERSION=v1.x.y sh install.sh`. The `--allow-unverified` switch disables this safeguard. Use `--adopt` to keep an existing service under its current owner.

**Entware only.** Run these commands in the source directory only to transfer the existing `S97usque` service to FSR. Use `--adopt` separately.

```sh
sh install.sh --takeover-usque --dry-run &&
sh install.sh --takeover-usque
```

FSR updates the panel, CLI and scripts. Before replacing `/opt/etc/init.d/S97usque` it verifies a backup of the service, hooks and `fsr.conf` in `/opt/etc/fsr/backup`. The binary, profile, D2K and external AdGuard Home are preserved. WARP may briefly disconnect. If PID identity is ambiguous, stop usque using its current manager and retry. Ownership transfer is a manual SSH operation.

</details>

<details>
<summary><strong>Updates, backups and the two types of rollback</strong></summary>

**Check the installed version before updating.** Automatic recovery of panel files requires v0.3.2 or later already on the router. Back up and retain SSH access when moving from v0.3.1 or earlier. Select one component at a time in Updates. A five-second GitHub timeout for one component leaves the other results visible.

FSR checks SHA-256 for FSR and usque using HTTPS-capable `curl`, `jq`, `sha256sum` and either `tar` with gzip or `unzip`. Missing or mismatched hashes stop these updates. Both files come from the same GitHub release without independent publisher signature verification. D2K and SmartDNS use their own update mechanisms.

- **FSR** verifies `fsr-<tag>.tar.gz` against `SHA256SUMS`. `install.sh` must be at the root or under one wrapper such as `fsr-0.7.8/`. Links, absolute paths, `..` and files outside that root are rejected. Background installation uses `--adopt`. HTTP 202 means started. The tab reloads after eight seconds.
- **D2K** runs its native updater on both platforms. Status and release notes come from `update.json`.
- **usque** requires `$FSR_ETC/usque.owned` created during installation or explicit Entware takeover. For 32-bit `mipsle` and `mips`, FSR downloads `usque-linux-<arch>-softfloat` (usque v5.0.0) from the latest FSR release and checks `SHA256SUMS-usque-softfloat`, the ABI and startup. The installer replaces an incompatible managed build even at the same version. ARM and other architectures use the official ZIP with `checksums.txt`. The updater restores the old binary if restart fails. Update external tunnels through their own manager.
- **SmartDNS** must already be installed. FSR compares versions before and after `opkg update` and `opkg upgrade smartdns`, or `apk update` and `apk upgrade smartdns`. In active local mode it also runs `smartdns-sync.sh apply` and verifies its process's UDP socket. Update manually when another instance or OpenWrt’s system SmartDNS is enabled.

FSR snapshots the program in `$FSR_RUN/prev-fsr`. Within ten seconds the panel must return HTTP 200 and JSON with `ok: true` and the expected version. Empty or wrong responses and installer failures trigger restoration and a second panel check. The Updates dialog shows the target version, time and result from `action=status` → `fsr_update`. Diagnostics and confirmation remain available during installation.

For `recovery_failed` inspect `$FSR_RUN/updater.log` over SSH and copy `$FSR_RUN/prev-fsr` before rebooting. The default `/tmp/fsr-run` is temporary.

Run one command from `/opt/share/fsr/scripts` or `/usr/share/fsr/scripts` on OpenWrt. Each update backs up settings. `$FSR_RUN/update.lock` prevents conflicting changes by the UI, CLI, watchdog and network hooks.

`sh updater.sh fsr` · `sh updater.sh usque` · `sh updater.sh smartdns`

**Network rollback** restores checkpoint settings unless the initiating tab confirms connectivity with `arm_token` within 60 seconds. Wait in that tab. Choose a backup manually in Rollback. This timer is independent of program recovery and leaves D2K and SmartDNS versions unchanged.

</details>

<details>
<summary><strong>Memory profiles and verification status</strong></summary>

FSR uses POSIX sh, jq and lighttpd or uhttpd. The panel itself uses roughly 1.5–2 MB of RAM. Setup selects a profile. Actual use depends on enabled services. `GOMEMLIMIT` is a soft Go limit. For Lite, allow 256–512 MB of swap on the Entware drive.

| Profile | Router RAM | Target configuration |
| --- | --- | --- |
| Lite | 128 MB | zram + D2K + WARP · `GOMEMLIMIT=12M` · Telegram via WARP by default |
| Standard | 256 MB | D2K + WARP · `GOMEMLIMIT=16M` · Telegram via WARP by default |
| Full | 512+ MB | All modules, Telegram via WARP or d2ktg · `GOMEMLIMIT=24M` |

Netcraze Titan SE results come from earlier field tests. The v0.7.8 checks use an isolated Linux network and virtual routers running OpenWrt 24.10.8 (opkg) and 25.12.7 (apk) in QEMU.

| Component | Status |
| --- | --- |
| Panel, PWA, themes and D2K | Previously tested on Netcraze Titan SE |
| WARP routing, Fail-Open, port selection | Previously tested on Netcraze Titan SE |
| External DNS, isolated SmartDNS (~7.5 MB VmRSS) | Previously tested on Netcraze Titan SE |
| Parser, CSRF, rollback, policy and backup tests | 78/78 · `sh` + `busybox sh` |
| Load on 128/256 MB | Field testing pending |
| Automatic local DNS for all LAN clients | Configure port 53 forwarding manually |

</details>

<details>
<summary><strong>Commands, removal and release packaging</strong></summary>

| Command | Action |
| --- | --- |
| `fsr status` | Status |
| `fsr selfcheck` | Run 15 checks |
| `fsr sync` | Apply routes |
| `fsr backup` | Create a backup |
| `fsr rollback` | Restore the latest backup |
| `fsr restart` | Restart the panel |

**Removal.** Choose one command. On Entware `--with-usque` also removes the FSR-installed `/opt/sbin/usque` binary. OpenWrt removal includes the managed WARP profile. When migrating from v0.1.0, check the original `S80lighttpd` state manually. FSR leaves this service in place.

| Platform | Example |
| --- | --- |
| Entware | `sh /opt/share/fsr/uninstall.sh` |
| Entware + usque | `sh /opt/share/fsr/uninstall.sh --with-usque` |
| OpenWrt | `sh /usr/share/fsr/uninstall.sh` |

FSR stops its services, removes recorded routes, its own hooks and managed `S97usque`. Stop or cleanup errors leave scripts in place for a retry. A manually installed `opera-proxy`, external tunnel, D2K, AdGuard Home and third-party SmartDNS remain intact.

**Build from a checkout.** The script reads `scripts/lib.sh` for the version, packages an explicit file list and tests extraction with the updater validator. Outputs are `dist/fsr-v0.7.8.tar.gz` and `dist/SHA256SUMS`.

```sh
sh scripts/build-release.sh && (cd dist && sha256sum -c SHA256SUMS)
```

</details>

<details>
<summary><strong>Diagnostics, command line and license</strong></summary>

Transport and limits offers free port selection for FSR and SmartDNS, a process list and memory profiles. The log supports filtering by FSR, usque and D2K, pause, verbose logging and clearing. FSR and GitHub diagnostics generate a report via POST, masking IPv6, MAC, WAN IPv4 and secrets without external IP services. Review the preview before downloading or sharing.

See [warp-cli options and builds](tools/warp-cli/README.md). The `warp_migrate_test` action is also available for manual checks. Panel responses omit profile contents and proxy credentials.

**Disclaimer**

**FSR** is provided "AS IS" under the MIT License strictly for educational, research, and local network administration purposes on your own router hardware. You are solely responsible for complying with applicable laws, backing up your router configuration, and any changes made to your device. The author is not responsible for connectivity loss or third-party components (`D2K`, `usque`, `SmartDNS`, `opera-proxy`).

</details>

[MIT](LICENSE) · [SECURITY](SECURITY.md) · [CHANGELOG](CHANGELOG.md) · [CONTRIBUTING](CONTRIBUTING.md) · [THIRD_PARTY_NOTICES](THIRD_PARTY_NOTICES.md)
