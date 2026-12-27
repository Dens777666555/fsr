# FSR — Free Smart Router (DPI · DNS · WARP)

<p align="center">
  <a href="README.md">Русский</a> ·
  <strong>English</strong> ·
  <a href="README.zh.md">简体中文</a> ·
  <a href="README.ar.md">العربية</a> ·
  <a href="README.fa.md">فارسی</a>
</p>

> [!IMPORTANT]
> **Disclaimer:** **FSR** is provided "AS IS" under the MIT License strictly for educational, research, and local network administration purposes on your own router hardware. You are solely responsible for complying with applicable laws, backing up your router configuration, and any changes made to your device. The author is not responsible for connectivity loss or third-party components (`D2K`, `usque`, `SmartDNS`, `opera-proxy`).

**FSR (Free Smart Router)** is a free offline web panel for **Keenetic / Netcraze (Entware)** and **OpenWrt 22.03, 23.05, 24.10 and 25.12** (experimental).

It unifies **D2K**, **Cloudflare WARP MASQUE (`usque`)**, **DNS / SmartDNS**, **Opera Proxy** fallback, live network diagnostics, per-service and per-device routing, backups, and a 60-second auto-rollback directly on your router — with no paid subscriptions and no external VPS required.

- **Zero Python, low RAM:** `lighttpd` (or `uhttpd` on OpenWrt) + POSIX `sh` + `jq` (~1.5–2 MB RAM).
- **Offline 5-language UI (with RTL):** Russian, English, Simplified Chinese, Arabic, and Persian.
- **FSR `v0.5.2`** brings SmartDNS and AI controls to the overview. Select **Test providers** to compare six DoH response times without changing the selected provider. Open **Expert → D2K engine** for the full catalog, protocol filters and search. All 56 shell tests run under POSIX sh and BusyBox sh. Run `sh install.sh --dry-run` before installing.
- The sphere shows total incoming speed and the number of targets. Six rays summarize the entire snapshot. A target may appear in several states. Select the sphere or **All flows** to sort the top 15 by speed, volume or name, or enter a domain to test it. **❄** switches between a glass sphere and a snow globe. By default, winter mode runs from December 15 through January 15. Reduced motion stops the animation.
- A plain HTTP 403 leaves the cause open. HTTP 451 or an explicit regional warning in the first 2 KB suggests a geographic restriction. WARP reports when only HTTP/2 was tested. For UDP checks, install netcat with UDP support or socat.

### Interface Preview (Light & Dark Themes)

| Light Theme | Dark Theme |
| :---: | :---: |
| ![FSR Autopilot — Light](docs/screenshots/autopilot-light.png) | ![FSR Autopilot — Dark](docs/screenshots/autopilot-dark.png) |

Chrome screenshots use test data with five families and four TSPU boxes. See the [D2K catalog](docs/screenshots/expert-d2k.png) and [mobile overview](docs/screenshots/autopilot-mobile.png).

---

## Key Features

1. **Selective Routing via Cloudflare WARP (`usque`):** route YouTube, IPTV, Telegram, or custom subnet lists through free WARP MASQUE. Watchdog monitors real tunnel traffic, drops routes on failure (*Fail-Open*), toggles HTTP/3 ↔ HTTP/2 in `auto` mode, and probes alternative endpoints/ports.
2. **Direct connections with D2K** keep regular traffic off the tunnel. The dashboard shows live searches, domain families and TSPU boxes on both platforms.
3. **DNS & Isolated SmartDNS:** respects existing external DNS (such as AdGuard Home) without modifying it, or runs an isolated local SmartDNS instance on `127.0.0.1:5354` without touching foreign SmartDNS configs.
4. **Optional Opera Proxy fallback (EU / AM / AS)** On demand FSR installs Opera Proxy and tries to install `hev-socks5-tunnel` via `opkg` or `apk`. With SOCKS5 and TUN available, `opera0` carries TCP traffic for selected sites from LAN devices, respecting client exclusions. UDP and QUIC are unsupported. Automatic fallback switches back when WARP recovers. Manual Opera stays active. Without a working tunnel only the router's local HTTP proxy at `127.0.0.1:18080` is available.
5. **Experimental WARP Exit Region (`tools/warp-cli`):** test temporary UDP SOCKS5 donor QUIC migration and verify actual `loc`, `colo`, and `warp` via Cloudflare trace.
6. **Safety First:** `--dry-run` pre-checks, 60-second Dead-Man's Switch auto-rollback (`arm_token`), manual restore points, dynamic CSRF protection, and sanitized privacy-safe diagnostics.

**Opera diagnostics.** The Opera card shows the current step and the last eight sanitized events from `$FSR_RUN/opera-last.log` (30 events maximum). Try another region if selection times out after 12 seconds or Opera API returns 801. A busy port (18080) and an unavailable `opera0` tunnel have separate messages. If a region change fails, the error identifies the attempted region even if the old one recovers.

When WARP or YouTube fails, or a warning reports zero routing rules, Self-check can take you directly to installation or activation of the backup. Installing leaves the proxy off. With FSR-managed `usque` you can also probe 54 address and port pairs. Apply the result separately.

In **Expert → Transport and limits**, the WARP endpoint card shows the active SNI. Apply a preset or a custom domain to pin `USQUE_SNI`. With **Default**, the watchdog tries `www.google.com`, `ya.ru` and then the standard name, moving on after each pair of failed checks. After an SNI change, repeat the endpoint check (9 addresses × 6 ports).

---

## Installation (Keenetic / Netcraze Entware)

### Option A: GitHub Clone (SSH port `222`)
```sh
opkg update && opkg install git-http ca-bundle
rm -rf /tmp/fsr-src && git clone --branch v0.5.2 https://github.com/Dens777666555/fsr.git /tmp/fsr-src
sh /tmp/fsr-src/install.sh --dry-run   # safe check, no changes
sh /tmp/fsr-src/install.sh             # install
```

### Option B: Release Tarball with SHA-256 Verification
Download **`fsr-v0.5.2.tar.gz`** and **`SHA256SUMS`** from [Release v0.5.2](https://github.com/Dens777666555/fsr/releases/tag/v0.5.2), copy to `/tmp/`, and run:
```sh
cd /tmp && sha256sum -c SHA256SUMS && mkdir -p /tmp/fsr-src && tar -xzf fsr-v0.5.2.tar.gz -C /tmp/fsr-src && sh /tmp/fsr-src/install.sh
```

Open the panel inside your trusted LAN (never expose port `8095` to WAN):
```text
http://192.168.1.1:8095
```

### Manual upgrade from an earlier release over SSH

On Keenetic / Netcraze with Entware, prepare v0.5.2 in `/tmp/fsr-src`. To let FSR manage an existing `S97usque`, use these commands in place of the regular install. The first one only previews the changes.

```sh
sh /tmp/fsr-src/install.sh --takeover-usque --dry-run
sh /tmp/fsr-src/install.sh --takeover-usque
```

FSR backs up `S97usque`, the hooks and `fsr.conf` before switching ownership. The usque binary and profile, D2K and external AdGuard Home stay unchanged. To keep external control, use `--adopt` separately. Both Opera modes work with an external WARP tunnel.

## OpenWrt 22.03 / 23.05 / 24.10 / 25.12 (experimental)

FSR supports **OpenWrt 22.03, 23.05 and 24.10 with `opkg`** and **25.12 with `apk`**. It detects the package manager automatically. You need `procd` and `fw4`. The separate `inet fsr_masque` table keeps LuCI, `dnsmasq` and existing firewall chains intact.

Install D2K separately. FSR detects `/opt/d2k/`, `/tmp/d2k/live.json` or `/etc/init.d/d2k` and leaves D2K settings intact. OpenWrt has the full D2K controls, live data, updates and Telegram routing via `d2ktg`. Service commands need a working init script. Without D2K the panel shows a short notice.

```sh
sh install.sh --dry-run
sh install.sh
fsr status
fsr selfcheck
```

## Uninstall
```sh
sh /opt/share/fsr/uninstall.sh   # Keenetic / Entware
sh /usr/share/fsr/uninstall.sh   # OpenWrt
```

See the full Russian documentation in [README.md](README.md), security policy in [SECURITY.md](SECURITY.md), and release history in [CHANGELOG.md](CHANGELOG.md).
