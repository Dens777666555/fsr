# FSR — Free Smart Router (DPI · DNS · WARP)

<p align="center">
  <a href="README.md">Русский</a> ·
  <a href="README.en.md">English</a> ·
  <strong>简体中文</strong> ·
  <a href="README.ar.md">العربية</a> ·
  <a href="README.fa.md">فارسی</a>
</p>

> [!IMPORTANT]
> **免责声明：** **FSR** 依据 MIT 许可证按“原样”（AS IS）提供，仅用于学习、研究及本地自有路由器的网络管理。用户需自行遵守当地法律法规、做好配置备份并对设备变更承担全部责任。作者不对网络中断或第三方组件（`D2K`、`usque`、`SmartDNS`、`opera-proxy`）负责。

**FSR (Free Smart Router)** 是一款免费、无需 Python、完全离线的路由器 Web 面板与网络编排工具，支持 **Keenetic / Netcraze (Entware)** 以及 **OpenWrt 23.05 / 24.10（`opkg`，实验性支持）**。

它将 **D2K**、**Cloudflare WARP MASQUE (`usque`)**、**DNS / SmartDNS**、**Opera Proxy** 备用通道、实时网络诊断、按服务/按设备分流、配置备份与 60 秒自动回滚整合在路由器本地界面中，无需付费订阅或外部 VPS。

- **轻量离线：** `lighttpd`（OpenWrt 使用 `uhttpd`）+ POSIX `sh` + `jq`（约 1.5–2 MB 内存）。
- **内置 5 种语言离线界面（支持 RTL）：** 俄语、英语、简体中文、阿拉伯语、波斯语。
- **FSR `v0.4.0`：** 三态 WARP 连接状态指示、节点/端口自动探测、Opera Proxy 一键安装与自动备用、实验性 `warp-cli` 出口地区测试，已通过 44/44 项 POSIX + BusyBox 自动化测试。安装前请先运行 `sh install.sh --dry-run`。

---

## 核心功能

1. **Cloudflare WARP (`usque`) 选择性分流：** 可将 YouTube、IPTV、Telegram 或自定义网段走免费 WARP 隧道；Watchdog 实时检测隧道连通性，断线自动 *Fail-Open*、在 `auto` 模式下切换 HTTP/3 ↔ HTTP/2，并自动探测可用节点与端口。
2. **D2K 直连分流（Keenetic）：** 常规站点直连不占隧道，面板实时展示检索进度、域名族和状态。
3. **DNS 与隔离版 SmartDNS：** 自动识别并保护外部 DNS（如 AdGuard Home），或在 `127.0.0.1:5354` 运行独立 SmartDNS 实例，不覆盖外部配置。
4. **Opera Proxy 备用通道（`EU / AM / AS`）：** 支持从官方发布页一键安装（含 ELF 与 SHA-256 校验），并可在 WARP 进入 Fail-Open 时自动启用本地代理（`http://127.0.0.1:18080`）。
5. **实验性 WARP 出口地区测试（`tools/warp-cli`）：** 支持通过临时 UDP SOCKS5 中转测试 QUIC 迁移并检查 Cloudflare trace 返回的 `loc`、`colo` 与 `warp`。
6. **安全防护：** `--dry-run` 预检、60 秒失联自动回滚（`arm_token`）、手动还原点、动态 CSRF 校验与隐私脱敏诊断报告。

---

## 安装方法（Keenetic / Netcraze Entware）

### 方式 A：通过 GitHub 安装（SSH 端口 `222`）
```sh
opkg update && opkg install git-http ca-bundle
rm -rf /tmp/fsr-src && git clone --branch v0.4.0 https://github.com/Dens777666555/fsr.git /tmp/fsr-src
sh /tmp/fsr-src/install.sh --dry-run   # 安全预检，不做修改
sh /tmp/fsr-src/install.sh             # 正式安装
```

### 方式 B：下载发布包并校验 SHA-256
前往 [v0.4.0 发布页](https://github.com/Dens777666555/fsr/releases/tag/v0.4.0) 下载 **`fsr-v0.4.0.tar.gz`** 与 **`SHA256SUMS`**，上传至 `/tmp/` 后执行：
```sh
cd /tmp && sha256sum -c SHA256SUMS && mkdir -p /tmp/fsr-src && tar -xzf fsr-v0.4.0.tar.gz -C /tmp/fsr-src && sh /tmp/fsr-src/install.sh
```

在受信任的局域网内访问面板（请勿将 `8095` 端口暴露至公网）：
```text
http://192.168.1.1:8095
```

## OpenWrt 23.05 / 24.10（实验性）

实验性支持仅限使用 `opkg`、`procd` 和 `fw4`（`nftables`）的 **OpenWrt 23.05 / 24.10**，**暂不支持改用 `apk` 的 OpenWrt 25.12**。FSR 使用独立的 `inet fsr_masque` 表，不修改 LuCI、`dnsmasq` 或现有防火墙链。

```sh
sh install.sh --dry-run
sh install.sh
fsr status
fsr selfcheck
```

## 卸载
```sh
sh /opt/share/fsr/uninstall.sh   # Keenetic / Entware
sh /usr/share/fsr/uninstall.sh   # OpenWrt
```

完整说明请查看 [README.md](README.md)、安全策略 [SECURITY.md](SECURITY.md) 与更新日志 [CHANGELOG.md](CHANGELOG.md)。
