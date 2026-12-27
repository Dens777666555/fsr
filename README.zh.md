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

**FSR (Free Smart Router)** 是一款免费、离线的路由器管理面板，支持 **Keenetic / Netcraze (Entware)** 和 **OpenWrt 22.03、23.05、24.10、25.12**（实验性支持）。

它将 **D2K**、**Cloudflare WARP MASQUE (`usque`)**、**DNS / SmartDNS**、**Opera Proxy** 备用通道、实时网络诊断、按服务/按设备分流、配置备份与 60 秒自动回滚整合在路由器本地界面中，无需付费订阅或外部 VPS。

- **轻量离线：** `lighttpd`（OpenWrt 使用 `uhttpd`）+ POSIX `sh` + `jq`（约 1.5–2 MB 内存）。
- **内置 5 种语言离线界面（支持 RTL）：** 俄语、英语、简体中文、阿拉伯语、波斯语。
- **FSR `v0.5.2`** 在概览页提供 SmartDNS 和 AI 服务设置。点击**测试服务商**即可比较六家 DoH 服务商的响应时间，当前选择不会改变。在**专家模式 → D2K 引擎**中可查看完整目录、按协议筛选和搜索目标。56 项脚本测试均在 POSIX sh 和 BusyBox sh 下运行。安装前请先运行 `sh install.sh --dry-run`。
- 球体内显示总接收速度和目标数。六条曲线反映完整快照中的六种状态，同一目标可以属于多个类别。点击球体或**全部流量**，可以对最活跃的 15 条记录按速度、流量或名称排序，也可以输入域名进行检测。点击 **❄** 可在玻璃球和雪景球之间切换。默认从 12 月 15 日到次年 1 月 15 日开启冬季模式。启用系统的减少动态效果选项后，动画会停止。
- 普通 HTTP 403 只表示访问被拒绝。HTTP 451 或响应正文前 2 KB 的明确提示才表示可能有地区限制。若 WARP 只检测了 HTTP/2，面板会提醒安装支持 UDP 的 netcat 或 socat。

---

## 核心功能

1. **Cloudflare WARP (`usque`) 选择性分流：** 可将 YouTube、IPTV、Telegram 或自定义网段走免费 WARP 隧道；Watchdog 实时检测隧道连通性，断线自动 *Fail-Open*、在 `auto` 模式下切换 HTTP/3 ↔ HTTP/2，并自动探测可用节点与端口。
2. **D2K 直连分流** 让普通网站的流量直接传输。两个平台均可查看实时探测进度、域名族和 TSPU 设备。
3. **DNS 与隔离版 SmartDNS：** 自动识别并保护外部 DNS（如 AdGuard Home），或在 `127.0.0.1:5354` 运行独立 SmartDNS 实例，不覆盖外部配置。
4. **Opera Proxy 备用通道（EU / AM / AS）** 按需安装 Opera Proxy 时，FSR 会尝试通过 `opkg` 或 `apk` 安装 `hev-socks5-tunnel`。若支持 SOCKS5 且 TUN 可用，`opera0` 会为局域网中未排除的设备透明转发选定网站的 TCP 流量。不支持 UDP 或 QUIC。WARP 恢复后会自动切回，手动启用的 Opera 则继续运行。隧道不可用时，仅提供路由器本机的 HTTP 代理 `127.0.0.1:18080`。
5. **实验性 WARP 出口地区测试（`tools/warp-cli`）：** 支持通过临时 UDP SOCKS5 中转测试 QUIC 迁移并检查 Cloudflare trace 返回的 `loc`、`colo` 与 `warp`。
6. **安全防护：** `--dry-run` 预检、60 秒失联自动回滚（`arm_token`）、手动还原点、动态 CSRF 校验与隐私脱敏诊断报告。

**Opera 诊断**。Opera 卡片显示当前步骤及最近 8 条脱敏记录。私有日志 `$FSR_RUN/opera-last.log` 最多保留 30 条。若节点在 12 秒内未响应或 Opera API 返回 801，请更换区域。端口 18080 被占用和 `opera0` 隧道启动失败会分别提示。更换区域失败后，即使已恢复原连接，错误信息仍会指明本次尝试的区域。

若 WARP 或 YouTube 检测失败，或路由检查警告规则数为零，可通过自检窗口安装或启用备用代理。安装后需单独启用。若 `usque` 由 FSR 管理，还可检测 54 组地址和端口，确认后再应用结果。

在“专家 → 传输与限制”的 WARP 节点卡片中可以查看当前 SNI。选择预设或输入自定义域名并应用，即可固定 `USQUE_SNI`。选择“默认”后，每当连续两次检查失败，看门狗都会依次切换到 `www.google.com`、`ya.ru`，然后回到默认名称。更改 SNI 后，请重新检测节点（9 个地址 × 6 个端口）。

---

## 安装方法（Keenetic / Netcraze Entware）

### 方式 A：通过 GitHub 安装（SSH 端口 `222`）
```sh
opkg update && opkg install git-http ca-bundle
rm -rf /tmp/fsr-src && git clone --branch v0.5.2 https://github.com/Dens777666555/fsr.git /tmp/fsr-src
sh /tmp/fsr-src/install.sh --dry-run   # 安全预检，不做修改
sh /tmp/fsr-src/install.sh             # 正式安装
```

### 方式 B：下载发布包并校验 SHA-256
前往 [v0.5.2 发布页](https://github.com/Dens777666555/fsr/releases/tag/v0.5.2) 下载 **`fsr-v0.5.2.tar.gz`** 与 **`SHA256SUMS`**，上传至 `/tmp/` 后执行：
```sh
cd /tmp && sha256sum -c SHA256SUMS && mkdir -p /tmp/fsr-src && tar -xzf fsr-v0.5.2.tar.gz -C /tmp/fsr-src && sh /tmp/fsr-src/install.sh
```

在受信任的局域网内访问面板（请勿将 `8095` 端口暴露至公网）：
```text
http://192.168.1.1:8095
```

### 通过 SSH 从旧版手动升级

在使用 Entware 的 Keenetic / Netcraze 上将 v0.5.2 解压到 `/tmp/fsr-src`。如需让 FSR 接管现有的 `S97usque`，请用以下命令替代普通安装。第一条仅预览更改。

```sh
sh /tmp/fsr-src/install.sh --takeover-usque --dry-run
sh /tmp/fsr-src/install.sh --takeover-usque
```

FSR 先备份 `S97usque`、钩子脚本和 `fsr.conf`，再接管服务。usque 二进制文件和配置、D2K 及外部 AdGuard Home 均保持不变。如需保留外部管理，请单独使用 `--adopt`。外部 WARP 也可使用两种 Opera 模式。

## OpenWrt 22.03 / 23.05 / 24.10 / 25.12（实验性）

FSR 支持使用 `opkg` 的 **OpenWrt 22.03、23.05、24.10** 和使用 `apk` 的 **25.12**，会自动识别包管理器。系统需要 `procd` 和 `fw4`。FSR 使用独立的 `inet fsr_masque` 表，保留 LuCI、`dnsmasq` 和已有防火墙链。

请单独安装 D2K。FSR 通过 `/opt/d2k/`、`/tmp/d2k/live.json` 或 `/etc/init.d/d2k` 识别 D2K，并保留其配置。OpenWrt 支持完整的 D2K 功能，包括实时数据、引擎控制、更新和通过 `d2ktg` 路由 Telegram。执行服务命令需要可用的启动脚本。未安装 D2K 时，面板仅显示简短提示。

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
