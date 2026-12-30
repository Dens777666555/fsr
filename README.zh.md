# FSR v0.7.7 — Free Smart Router

<p align="center">
  <a href="README.md">Русский</a> ·
  <a href="README.en.md">English</a> ·
  <strong>简体中文</strong> ·
  <a href="README.ar.md">العربية</a> ·
  <a href="README.fa.md">فارسی</a>
</p>

适用于 **Keenetic / Netcraze（Entware）** 和 **OpenWrt** 的本地面板。用电脑或手机就能管理路由、检测网站、恢复设置。界面资源全部在路由器上，无需 VPS 或订阅。

面板无需 Python，自身约占 **2 MB 内存**，其他服务另计。全新路由器会自动安装 D2K。OpenWrt 支持处于实验阶段，128/256 MB 路由器仍待实机验证。

| 深色模式 | 浅色模式 · 冬季雪球 |
| --- | --- |
| ![深色模式](docs/screenshots/autopilot-dark.png) | ![浅色模式 · 冬季雪球](docs/screenshots/autopilot-light.png) |

Chrome 截图使用测试数据。 [专家模式 · D2K 引擎](docs/screenshots/expert-d2k.png) · [网络健康度 12/15](docs/screenshots/health-issues.png) · [手机界面](docs/screenshots/autopilot-mobile.png) · [العربية](docs/screenshots/desktop-ar.png) · [فارسی](docs/screenshots/desktop-fa.png) · [فارسی · موبایل](docs/screenshots/mobile-fa.png)

侧栏的**服务内存**随路由器状态一起刷新。手机上请打开“模块”。各条形的长度以占用内存最多的服务为基准。D2K 和 Opera 分别合计各自进程的内存。Telegram 通过 WARP 连接时，内存只计入 WARP。`VmRSS` 总和可能重复计算共享内存页。

浏览器会在两次状态更新之间平滑滚动**路由器**图表。CPU、内存和温度分别达到 70%、75% 和 68 °C 时变为琥珀色，达到 85%、88% 和 78 °C 时变为红色。标签页隐藏或系统启用“减少动态效果”时，动画停止。测试数据展示了正常负载（[深色](docs/screenshots/router-normal-dark.png)、[浅色](docs/screenshots/router-normal-light.png)）和高负载（[深色](docs/screenshots/router-high-dark.png)、[浅色](docs/screenshots/router-high-light.png)）下的图表。

进入专家模式前请阅读提示。默认选中“留在自动模式”。只有勾选复选框并确认进入，浏览器才会记住选择。查看使用测试数据的 Chrome 截图（[深色](docs/screenshots/expert-warning-dark.png)和[浅色](docs/screenshots/expert-warning-light.png)）。

屏幕宽度小于 1024 像素时，[专家模式的五个标签页](docs/screenshots/expert-mobile.png)固定在模式切换器下方，可水平滑动。

[概览](docs/screenshots/foreign-overview.png) · [境外出口](docs/screenshots/foreign-exit.png) · [荒野乱斗检测](docs/screenshots/geo-service.png) · [单个网址](docs/screenshots/geo-single.png) · [手机 RTL](docs/screenshots/foreign-rtl.png)

## FSR 为 D2K 和 SmartDNS 增加了什么

- **D2K ↔ WARP。** D2K 找不到可用方案时，一键将网站切换至免费的 Cloudflare WARP MASQUE，之后也能一键切回。
- **隧道恢复。** WARP 节点选择器检测 54 种地址和端口组合，支持 SNI 伪装、H3 和 H2。隧道断开时，Fail-Open 恢复直连。
- **自定义 WARP 中转。** 在高级设置中加载 WireGuard 文件或填写支持 UDP 的 SOCKS5 代理，切换前可验证实际出口国家。
- **境外出口。** 选择欧洲 (NL)、美国 (US) 或亚洲 (SG)，开启经 WARP 连接的 Opera。默认仅对列表内的网站使用 Opera。YouTube、IPTV 和 Telegram 组仍可通过 WARP 使用 UDP 和 QUIC。
- **检查网站。** 输入域名或从 [13 个游戏和服务](docs/screenshots/probe-menu.png)中选择一项，在一张表中对比 DNS、D2K 直连和 WARP。`opera0` 运行时，表格中还会显示 Opera 检测结果。
- **SmartDNS 与 AdGuard Home 共存。** 独立运行解析器，按需启用 AI、DoH 和游戏规则，在图表中比较六家服务商的响应时间。
- **家庭设备。** 在实时列表中让电视或电脑绕过隧道。受保护的配置更改后，如果浏览器无法确认连通性，系统将在 60 秒后回滚。
- **实时流量。** 只有活跃状态才会显示从球体延伸的波浪线。冬季点按或轻扫雪景球即可扬起雪花。移动指针或拖动手指可略微转动球体。

## 快速安装

通过 SSH（`root`）连接路由器并执行一条命令 —— `get.sh` 会自动更新软件包、下载 `fsr-v0.7.7.tar.gz`、校验 `SHA256SUMS`、检测型号/CPU/内存并依次安装 **D2K → SmartDNS → WARP → FSR 面板**（若已安装则原地无损更新）：

```sh
sh -c "$(curl -fsSL https://raw.githubusercontent.com/Dens777666555/fsr/main/get.sh)"
```

如果路由器尚未安装 `curl`，可使用 `wget`：

```sh
sh -c "$(wget -qO- https://raw.githubusercontent.com/Dens777666555/fsr/main/get.sh)"
```

安装完成后访问 **`http://192.168.1.1:8095`**（替换为路由器 LAN 地址）。**面板没有密码，仅限可信局域网访问。**

在装有 LuCI 的 OpenWrt 上，打开**服务 → FSR**。通过 HTTP 访问时，面板直接嵌入 LuCI。通过 HTTPS 访问时，点击按钮即可在新标签页中打开 HTTP 面板。链接使用 `fsr.conf` 中的端口。卸载 FSR 时会移除对应的菜单项。面板无法访问时，可在此页面使用已有的 LuCI 权限启动或重启服务。

<details>
<summary><strong>如果路由器无法直连 GitHub（手动 / 离线安装）</strong></summary>

先备份路由器配置。v0.7.7 发布后，从同一[发行版](https://github.com/Dens777666555/fsr/releases)下载 `fsr-v0.7.7.tar.gz` 和 `SHA256SUMS`。在下载目录执行对应平台的命令，替换路由器 IP 和 SSH 端口。

### Keenetic / Netcraze · Entware

需要安装 Entware 并允许 root 通过 SSH 登录。示例端口为 `222`。

```sh
scp -O -P 222 fsr-v0.7.7.tar.gz SHA256SUMS root@192.168.1.1:/tmp/
ssh -p 222 root@192.168.1.1
```

### OpenWrt 22.03–25.12

22.03、23.05、24.10 使用 `opkg`，25.12 使用 `apk`。需要 `procd`、`fw4` 和 `nft`。若已由外部服务管理 `usque0`，请在两次运行安装脚本时都加上 `--adopt`。

```sh
scp -O fsr-v0.7.7.tar.gz SHA256SUMS root@192.168.1.1:/tmp/
ssh root@192.168.1.1
```

### 通过 SSH 在路由器上操作

校验文件并查看安装计划。发生错误时请停止，每次解压都应使用新目录。

```sh
cd /tmp && sha256sum -c SHA256SUMS &&
mkdir -m 700 fsr-0.7.7 && tar -xzf fsr-v0.7.7.tar.gz -C fsr-0.7.7 &&
cd fsr-0.7.7 && sh install.sh --dry-run
```

检查通过后，在当前目录执行 `sh install.sh`。将 `http://192.168.1.1:8095` 的地址换成路由器 LAN 地址后访问。**面板没有密码，仅限可信局域网访问。**

</details>

在全新路由器上执行 `sh install.sh` 即可分五步安装。FSR 先显示型号、CPU、内存、磁盘可用空间和资源配置，再依次安装 D2K、SmartDNS、WARP 和面板。使用 `--dry-run` 可在不写入文件的情况下查看计划。若 `/opt` 或 OpenWrt 目标分区（`/overlay` 或 `/`）可用空间不足 20 MiB，安装将停止。解压 D2K 需要额外空间，包括 `/tmp` 中的空间。

FSR 使用 D2K 项目的 `latest.json` 核对压缩包的 SHA-256。下载失败、架构不支持或校验失败时，安装程序会发出警告，跳过 D2K 并继续。要主动跳过下载，请执行 `sh install.sh --skip-d2k`。FSR 保留现有的 D2K 和外部 DNS 设置。对于外部管理的隧道，请使用 `--adopt`。

## 技术参考

<details>
<summary><strong>如何看概览页</strong></summary>

**路由组。** 数字表示列表条目数，横条以最大的列表为参照。隧道路径要求隧道处于活动状态，且系统规则与 FSR 记录相符。部分生效时显示 `3/5` 这样的比例。Telegram 可使用独立的 `d2ktg` 进程。自定义行还显示排除的设备数。点击 `+` 添加条目，点击卡片管理路由。

**网络健康度。** 总分来自全部 15 项检查。五行概括 WARP 与 YouTube、直连 WAN、DNS、D2K 和 Telegram。点击卡片查看最近的报告，点击“自检”重新检测。更改模块、SNI、节点、Opera 或 D2K 后，面板会在最后一次成功修改的 3.5 秒后检查，并合并重叠请求。

**隧道与 DNS。** 速率和收发总流量来自当前活动接口，流量自接口启动时累计。破折号表示暂无数据。DNS 状态取自最近一次检查。AI、DoH 和游戏标签仅反映本地模式。备用通道的文字区分就绪和正在使用。

在页眉选择浅色、自动或深色。自动模式跟随系统。面板支持俄语、英语、简体中文、阿拉伯语和波斯语。

[5 个家族和 4 个盒子](docs/screenshots/small-catalog.png)

</details>

<details>
<summary><strong>D2K 引擎、实时流量与设备</strong></summary>

![专家模式 · D2K 引擎](docs/screenshots/expert-d2k.png)

D2K 为常用网站寻找直连方案。当前探测显示阶段、时间、尝试次数和探针数。可在此检查更新、重启、清除方案和启停 D2K。原有夜间自动更新设置会保留。

在自动模式中打开 [WARP 建议](docs/screenshots/warp-recommendations.png)。此处列出匹配时间已达一分钟、已尝试至少五次的目标以及尚无可用方案的分组。可先检查单个网站或整个列表。批量转入需要确认。已隐藏或已添加到 WARP 的域名不会再次列出。

点击家族和 TSPU 盒子摘要打开**专家 → D2K 引擎**。全部、QUIC、TLS 筛选适用于两个网格。域名或 IP 搜索与流列表同步。混合盒子在各协议中分别统计，在总数中只计一次。点击晶体查看目标，展开盒子查看绑定。

球体显示 `flow_health` 中的接收速率和目标数。六束光线表示双向交换、接收、停滞、空闲、无数据和未评估，状态可重叠。点击“全部流”可在最活跃的 15 项中搜索，并按速度、流量或名称排序。选择域名或输入后点击地球图标检测。概览始终覆盖所有目标。

[冬季模式](docs/screenshots/live-waves.png)下，[雪人](docs/screenshots/winter-d2k.png)向当前的黄色 D2K 进度格投掷雪球。已完成的步骤显示为绿色。雪景球中的雪花会在五秒内落下。页面转入后台时波浪暂停。系统开启减少动态效果后，动画将停用。

切换步骤时，雪人立即瞄准新的黄色进度格中心。雪球击中目标后会碎成五块冰晶。[深色主题](docs/screenshots/winter-d2k-dark.png) · [浅色主题](docs/screenshots/winter-d2k-light.png)

雪景球特写 · [深色](docs/screenshots/snow-globe-dark.png) · [浅色](docs/screenshots/snow-globe-light.png) · [摇动后](docs/screenshots/snow-globe-shake.png)

在“分组和路由”中查看 D2K 建议、临时 WARP 路由、给 D2K 作者的报告、返回 D2K 的操作和家庭设备名称、IP。可为单个设备保留直连。浏览器保存主题和手动冬季设置。默认按本地日期从 12 月 15 日到 1 月 15 日开启冬季模式。系统减少动态效果设置会关闭动画。

[分组和路由](docs/screenshots/expert-groups.png)

</details>

<details>
<summary><strong>SmartDNS、AdGuard Home 与网站检测</strong></summary>

在**专家 → DNS / SmartDNS** 中选择系统、外部或本地 DNS。FSR 自动检测外部 DNS，AdGuard Home 仍由原用户管理。本地 SmartDNS 使用独立配置，监听 `127.0.0.1:5354` 和 LAN 接口的 IPv4 地址，保留 `/opt/etc/smartdns` 和 `S38smartdns`。DNS 查询成功后，FSR 会自动重定向局域网内发往 UDP 和 TCP 端口 53 的普通 DNS 请求。Keenetic 使用 `FSR_DNS`，OpenWrt 使用 `inet fsr_dns`。列入 `exclude_clients.list` 的客户端跳过重定向。OpenWrt 的 dnsmasq 也会使用本地 SmartDNS，因此选择路由器作为 DNS 的例外设备仍会使用该上游。

看门狗每次检查后等待 2 秒。进程退出或不再应答时，FSR 会撤销重定向并恢复原来的 DNS。检查再次成功后会恢复重定向。关闭服务、切换模式、回滚或卸载也会清除规则。若要使用路由器的 DNS，请关闭浏览器或手机中自定义的安全 DNS（DoH）。

若端口 `5354` 已由其他服务占用，FSR 会切换至 `external` 模式，保留对方的进程和配置。对于自己管理的 SmartDNS，FSR 自检会向 `127.0.0.1:5354` 查询 `example.com` 的 A 记录。端口已打开却无 DNS 应答时，面板会发出警告。

首页可管理本地 AI 分组（ChatGPT、Gemini、Claude）、DoH、游戏和媒体。点击“测试服务商”后，路由器测量六家 DoH 服务的响应时间。最快的 HTTP 200 响应显示为绿色，勾号标出当前选择。测试保留现有选择。自检会检查本地 SmartDNS 的进程、套接字和 DNS 应答，其他模式下检查域名解析。

启用 DoH 后，SmartDNS 的常规查询使用 Cloudflare 和 AdGuard 的 HTTPS 服务以及 Yandex 的 TLS 服务。AI 组仍使用所选的提供商。

SmartDNS 只向选定的 DoH 服务商发送 AI 查询，且不按延迟选择 IP，避免其他服务商的解析结果覆盖 `claude.ai` 的代理地址。如果服务不可用，请手动选择其他服务商。AI 分组还包括 `claude.com`、`antigravity.google`、`cloudcode-pa.googleapis.com` 和 `daily-cloudcode-pa.googleapis.com`。

“检测网站”比较直连、WARP 和 Opera。检测 Opera 时优先使用 FSR 的本地代理，无响应时再尝试 `opera0`。三个通道返回相同的 400、401、404 或 405 且无地区限制提示时，说明 API 有响应。三个通道均返回 403 且无地区限制提示时，可能是网站防护（WAF）。HTTP 5xx 表示服务器错误。若收到 HTTP 200、206、301 或 302，达到 512 KB 下载上限（`rc=63`）不会被误判为断线。[YouTube 检测示例](docs/screenshots/probe-youtube.png)。

直连失败而 WARP 可用时，可选择**添加到 WARP**或打开 [D2K 报告草稿](docs/screenshots/probe-d2k-report.png)。提交前请核对域名。FSR 不会自动发布报告。

[单站点报告](docs/screenshots/d2k-single.png) 只显示该域名、各路径的检测结果及该域名的历史记录。切换至[汇总报告](docs/screenshots/d2k-all.png) 即可查看所有记录。DNS 暂时故障时，[Opera 状态](docs/screenshots/opera-dns-cache.png) 会显示缓存地址上次解析成功的时间。若多个域名受影响，显示其中最早的时间，采用浏览器时区。解析恢复后，提示自动消失。

打开草稿时，FSR 从 `d2kc.log` 和 `d2kd.log` 的末尾各读取最多 64 KiB。[日志摘录](docs/screenshots/d2k-log-report.png)最多保留所选域名及相关搜索的 24 条记录，汇总报告最多保留 28 条异常搜索记录。摘录上限为 3.5 KiB，IP 地址、MAC 地址和识别出的密钥等敏感信息会被遮蔽。发送前请检查草稿。若链接过长，请复制 Markdown 并粘贴到 GitHub。截图使用了 [D2K 第 90 号问题](https://github.com/necronicle/d2k/issues/90)中的匿名化日志片段。

对于 [CS2/FACEIT](docs/screenshots/probe-cs2.png)、[Fortnite](docs/screenshots/probe-fortnite.png)、[Brawl Stars](docs/screenshots/probe-brawl-stars.png) 和 Roblox，路由器会检测 3–4 个 Web 节点。如果分组尚未走 WARP，可以一键添加。FSR 验证已知 IPv4 的路由，排除第三方 CDN。对局服务器由游戏实时分配。UDP 需要 **WARP H3** 或 **AWG**，Opera 仅支持 TCP。网页检测无法确认对局是否可用。[波斯语界面](docs/screenshots/probe-fa.png)。

Brawl Stars 还会检测 `https://store.supercell.com/brawlstars`。只有直连和 WARP 均返回 403、451 或超时，且 Opera 返回 200、206、301 或 302 并且没有地区限制提示时，才显示欧洲出口按钮。点击后会在 WARP 上启用 `geo`，为整个列表选择欧洲，只添加受影响的域名。其他 WARP 分组的路由保持不变。

[DNS 与 SmartDNS](docs/screenshots/expert-dns.png)

</details>

<details>
<summary><strong>OpenWrt、路径与系统服务</strong></summary>

安装程序检查 LAN IPv4，寻找 190–199 中的空闲路由表并安装缺少的软件包。`/etc/openwrt_release` 的优先级高于 Entware。OpenWrt 有两个包管理器时优先使用 `apk`，Keenetic 和 Netcraze 使用 `opkg`。OpenWrt 的 WARP 配置位于 `/etc/fsr/usque`，程序位于 `/usr/share/fsr/bin`。注册异常时查看 `/tmp/fsr-run/usque-reg.log`，成功注册后运行 `/etc/init.d/fsr restart`。

| 用途 | Keenetic / Entware | OpenWrt |
| --- | --- | --- |
| 配置 | `/opt/etc/fsr` | `/etc/fsr` |
| 面板文件 | `/opt/share/fsr` | `/usr/share/fsr` |
| 命令 | `/opt/bin/fsr` | `/usr/bin/fsr` |
| LAN | `br0` · `ndmc` | `network.lan.device` / `br-lan` · DHCP · `ip neigh` |
| 服务 | `S96fsr` · lighttpd | `/etc/init.d/fsr` · uhttpd |

FSR 保留 LuCI 和 fw4 的设置。本地模式下，FSR 会先将首个 dnsmasq 实例的 `server` 和 `noresolv` 保存到 `/etc/fsr/dnsmasq.before-lan`，然后临时切换上游。专用表 `inet fsr_masque` 处理 IPv4、MSS 和 NAT，可用 `nft list table inet fsr_masque` 检查。fw4 应允许 LAN 转发至隧道及已建立连接的回程流量。其他基础链仍可能丢弃数据包。

FSR 根据 `/opt/d2k/`、`/tmp/d2k/live.json` 或 `/etc/init.d/d2k` 识别 D2K。只有实时文件时可监控。管理命令需要可执行的 init 脚本。OpenWrt 桥接脚本将命令转给 `S99d2k`。保留原配置、`d2ktg` 的 Telegram 支持和原生更新。

对于外部管理的隧道，使用 `sh install.sh --adopt`。重新安装时沿用该选项。连接后运行 `fsr sync`，断开后运行 `/usr/share/fsr/scripts/routes-sync.sh down usque0`。由原管理者重启该服务。

在 Entware 上，`api.cgi` 负责发送 API 安全响应头。面板启动 lighttpd 时无需 `mod_setenv`。局域网访问限制和跨站请求伪造防护详见 [SECURITY.md](SECURITY.md)。

[OpenWrt 25.12](https://lists.openwrt.org/pipermail/openwrt-announce/2026-March/000081.html) · [nftables](https://netfilter.org/projects/nftables/manpage.html)

</details>

<details>
<summary><strong>WARP MASQUE、节点选择、SNI 和 Fail-Open</strong></summary>

WARP 开关控制 YouTube、IPTV 和自定义子网。Telegram 可单独选择隧道或 D2K。**专家 → 传输与限制**提供 H3、H2 和自动模式。正常状态要求进程、接口、规则有效，有接收流量或出口信息，且近期没有守护进程错误。缺少规则或连通性证据会警告。进程或接口停止时通道不可用。

**备用 AWG。** 对于由 FSR 管理的隧道，在**专家模式 → 传输与限制**中选择**备用 AWG**。若缺少 `warp-cli`，请确认下载并进行 SHA-256 校验。旧客户端需升级到支持 `-awg` 的版本。FSR 会保留已有的可执行文件。首次启动时，客户端向 Cloudflare 注册免费 WARP 密钥，单独存入权限为 `0600` 的 `awg.json`。启用前请阅读 [Cloudflare 条款](https://www.cloudflare.com/application/terms/)。

AWG 使用基于 UDP 的 WireGuard。FSR 每次仅运行一个隧道客户端，沿用 `usque0` 和原路由表。客户端最多尝试 20 组地址和端口。请保持当前标签页打开并等待确认。如果验证失败，60 秒内将触发回滚。UDP 被屏蔽时可尝试 H2。首页显示实际传输方式。要设置 SNI 或选择节点，请切回 MASQUE。借助中继选择出口国家需要 H3。

[传输 · 深色](docs/screenshots/awg-transport-dark.png) · [传输 · 浅色](docs/screenshots/awg-transport-light.png) · [首页 · 深色](docs/screenshots/awg-home-dark.png) · [首页 · 浅色](docs/screenshots/awg-home-light.png)

出口国家或地区（`loc`）和 Cloudflare 节点（`colo`）来自经隧道访问的 `/cdn-cgi/trace`。`$FSR_RUN/usque-loc` 缓存时间、接口标识和代码。自检和守护进程可提前刷新缓存。

**选择节点。** 检测含 `162.159.199.1`、`162.159.199.2` 在内的 9 个地址和 6 个端口（`443`、`8443`、`4443`、`500`、`1701`、`4500`）。H3 使用支持 HTTP/3 的 `curl`，也可用 `nc -u` 或 `socat` 配合 `hexdump` 或兼容的 `od` 检测 QUIC 响应。Entware 可手动安装工具。H2 需要支持 HTTP/2 的 `curl` 及 TCP 443。节点响应本身无法证明隧道可用。

在 Entware 上 — `opkg install netcat` / `opkg install socat`.

请在 5 分钟内应用。FSR 保存 `USQUE_ENDPOINT` 和 `USQUE_PORT`，创建私有配置副本，仅重启自己管理的 usque。`--adopt` 模式下外部隧道仍归原管理者控制。

**SNI。** 选择 `www.google.com`、`ya.ru`、`vk.com` 或填写小写域名，不含协议、路径和端口。应用后保存 `USQUE_SNI` 并重启受管隧道。选点使用该 TLS 名称连接 Cloudflare 地址。修改后请重新检测。活动 SNI 来自可确认的运行进程。

默认选项清除手动及临时设置。初始 SNI 为 `consumer-masque.cloudflareclient.com`。每连续失败两次，守护进程依次尝试 `www.google.com`、`ya.ru` 和默认值。可用名称保存在 `$FSR_RUN/usque-sni`，直到更改或重置。

连续两次失败后移除 FSR 的 WARP 路由。可用时由 `opera0` 接管。自动模式下受管 WARP 交替使用 H3 和 H2。H2 使用配置中的地址和 TCP 443，H3 保留选定的 UDP 端口。自动选点每 15 分钟至多一次，临时结果保存在 `$FSR_RUN`。守护进程先验证连接并恢复路由，再清除 Fail-Open。

[Cloudflare MASQUE](https://developers.cloudflare.com/cloudflare-one/team-and-resources/devices/cloudflare-one-client/deployment/firewall/#masque)

</details>

<details>
<summary><strong>专家 → 传输与限制 → 自定义 WARP 中转</strong></summary>

默认由 `usque` 连接最近的节点。若隧道由 FSR 管理，请点击**安装 warp-cli**。此工具单独下载，需等 FSR 发行版提供对应架构的程序和 SHA-256 校验值。通过 `--adopt` 接入的外部隧道仍由原管理者控制。

1. 使用 **WireGuard** 时，选择不超过 15,000 字节的本地 `.conf` 文件或粘贴其内容。仅支持一个 IPv4 对等端。
2. 使用 **SOCKS5** 时，填写支持 UDP ASSOCIATE 的服务器 `IPv4:端口`。用户名和密码可选。
3. 点击**测试出口**可查看国家 (`loc`) 和数据中心 (`colo`)，现有路由保持不变。点击**应用到隧道**后会创建还原点。若面板在 60 秒内未确认连接，FSR 将恢复原设置。

切换国家需要 HTTP/3 和 UDP。每次尝试最多使用临时服务器 15 秒。QUIC 迁移后立即断开临时服务器，流量随即直接经 Cloudflare WARP 传输。速度和可用国家取决于网络。**WARP MASQUE** 卡片显示当前出口。失败时恢复普通 `usque`，若已选择 `opera0` 且开启了 Opera 自动备用，则使用备用通道。

面板在本地读取文件，只有在测试或应用时才将配置发送至路由器。折叠中转设置会清空敏感输入框。之前保存的连接方式仍然有效。[命令行参考](tools/warp-cli/README.md)。

请仅在可信网络中输入凭据。SOCKS5 会向代理明文发送密码。应用后，配置和凭据分别保存在权限为 `0600` 的文件和私有还原点中。删除已保存的资料前，请先切换到其他模式。

[深色](docs/screenshots/country-dark.png) · [浅色](docs/screenshots/country-light.png) · [手机](docs/screenshots/country-mobile.png) · [从右至左](docs/screenshots/country-rtl.png)

</details>

<details>
<summary><strong>通过 WARP 连接 Opera 的境外出口</strong></summary>

在**专家 → 传输与限制 → 境外出口**中点击**一键安装**。普通安装不会下载它。对于 `arm64`、`armv7`、`mipsle` 和 `mips`，FSR 校验大小、ELF 头和已发布的 SHA-256，缺少校验和时会提醒。Entware 使用 `/opt/sbin/opera-proxy`，OpenWrt 使用 `/usr/bin/opera-proxy`。支持手动安装的 `/opt/bin/opera-proxy`，已有文件会保留。

选择区域并打开开关。NL、US、SG 是常见出口，实际地址由 Opera 分配。如果支持 `-server-selection first`，FSR 会直接使用首个节点并跳过测速，旧版则不传此参数。默认 `OPERA_VIA_WARP=1`，发往 Opera 服务网段和所选节点 IPv4 的流量经 `usque0` 转发。设为 `0` 可直连。

欧洲（NL）是主要稳定区域。美国和亚洲是否可用取决于 Opera 的服务器。切换可用区域前，FSR 会通过临时端口 `127.0.0.1:18081` 先测试新区域。如测试失败，原隧道继续运行。

- **仅限受地区限制的网站**（`OPERA_SCOPE=geo`）通过 `opera0` 转发 `presets/geo_exit.list` 中的域名。初始列表为空。在**专家 → 分组 → 列表文本编辑器**中可增删域名，每行一个，不含路径，最多 32 个。备份和回滚包含此列表。点击 Opera 卡片中的域名数量即可打开编辑器。每个域名最多缓存八个公网 IPv4 地址。若 DNS 三秒内无响应或未返回地址，则保留上次有效地址，直至解析成功或域名被移除。启用此模式后，守护进程每分钟检查一次地址，发现变化就更新路由。共用 CDN 地址的其他网站可能走相同路由，不同的 DNS 解析结果则可能无法匹配。
- **所有分流组**（`OPERA_SCOPE=all`）将各组及列表中的流量都转至 `opera0`，保留局域网排除规则。Opera 仅支持 TCP，无法传输 QUIC 和基于 UDP 的 IPTV。
- **WARP 故障时**，已开启的 Opera 会改为直连并暂时接管所有组。WARP 恢复后，原有范围会自动恢复。设置 `OPERA_AUTO_FALLBACK=1` 后，即使手动开关关闭，守护进程也可启动备用实例，恢复后会停止该实例。两个开关默认均关闭。

安装时会尝试通过 `opkg` 或 `apk` 安装 `hev-socks5-tunnel`。透明模式需要 `-socks-mode` 和可用的 TUN。Entware 上只禁用新安装的示例服务 `S99hev-socks5-tunnel` 的自启动，保留已有服务。

在 `--adopt` 模式下，FSR 不重启外部 `usque`。缺少 TUN、HEV 或 SOCKS5 时，可在路由器本机的应用中指定 HTTP 代理 `http://127.0.0.1:18080`。局域网客户端不会自动切换。

**启动失败时**，在 Opera 卡片查看当前步骤和原因。节点 12 秒超时或 API 返回 801 时请换区。端口被占用时检查 `127.0.0.1:18080`。接口失败时检查 HEV 和 TUN。切换失败后 FSR 会尝试恢复原区域。错误信息指向刚才尝试的区域。

WARP 或 YouTube 失败或规则数为零时，自检会建议安装或启用备用服务。安装和启用分开操作。受管 usque 还可直接启动选点，结果需单独确认应用。

`action=status` 返回 `active_tunnel`（`usque0`、`opera0` 或 `none`）和 `opera` 中的 `tun_installed`、`tun_up`、`tun_iface`、`mode`。区域表示所选代理区域。查看 `opera.last_reason`、`opera.last_region`、`opera.log_tail`。私有文件 `$FSR_RUN/opera-last.log` 最多保存 30 条脱敏事件。面板显示最后 8 条。

在 `geo` 模式下，`active_tunnel` 仍为 `usque0`。`opera` 中的 `scope` 和 `effective_scope` 分别表示设置范围和实际范围，`via_warp` 和 `routes_ready` 反映当前路由状态，`geo_count` 和 `geo_routed` 分别表示列表域名总数和已建立路由的域名数。

[Opera Proxy](https://github.com/Alexey71/opera-proxy/releases/latest) · [SOCKS5](https://github.com/Alexey71/opera-proxy/blob/v1.33.0/handler/socks.go)

</details>

<details>
<summary><strong>从 Git 安装、通过 SSH 升级与 usque 管理权</strong></summary>

v0.7.7 标签发布后，Entware 用户也可通过 Git 获取源码。请确保 `/tmp` 有足够空间并使用新目录。已有源码时直接在根目录运行 `sh install.sh --dry-run`。

```sh
opkg update && opkg install git-http ca-bundle &&
git clone --depth 1 --branch v0.7.7 https://github.com/Dens777666555/fsr.git /tmp/fsr-0.7.7 &&
cd /tmp/fsr-0.7.7 && sh install.sh --dry-run
```

`--dry-run` 在写文件前使用 `ip route` 和 `ip rule` 检查端口以及 190–199 路由表冲突。默认通过 HTTPS 下载 usque 并校验 SHA-256。用 `USQUE_VERSION=v1.x.y sh install.sh` 指定标签。`--allow-unverified` 会关闭此保护。使用 `--adopt` 保留外部服务的原有管理权。

**仅限 Entware。** 仅在要将现有 `S97usque` 交给 FSR 管理时，才在源码目录执行以下命令。不可与 `--adopt` 同用。

```sh
sh install.sh --takeover-usque --dry-run &&
sh install.sh --takeover-usque
```

FSR 更新面板、CLI 和脚本。替换 `/opt/etc/init.d/S97usque` 前会检查 `/opt/etc/fsr/backup` 中的服务、钩子和 `fsr.conf` 备份。保留程序、配置、D2K 和外部 AdGuard Home。WARP 可能短时中断。若无法确认 PID，请通过原管理方式停止 usque 后重试。接管只能通过 SSH 手动执行。

</details>

<details>
<summary><strong>更新、备份和两种回滚方式</strong></summary>

**自行更新前，请确认已安装的版本。** 面板文件自动恢复要求路由器上已安装 v0.3.2 或更高版本。从 v0.3.1 或更早版本升级前请备份并保留 SSH 访问。在“更新”中逐个选择组件。单个组件访问 GitHub 超时 5 秒后，其他结果仍会显示。

FSR 为自身和 usque 校验 SHA-256，需要支持 HTTPS 的 `curl`、`jq`、`sha256sum` 和支持 gzip 的 `tar` 或 `unzip`。缺少或不匹配的校验和会中止更新。文件和校验和来自同一 GitHub 发行版，未另行验证发布者签名。D2K 与 SmartDNS 使用各自的更新机制。

- **FSR** 使用 `SHA256SUMS` 校验 `fsr-<tag>.tar.gz`。`install.sh` 必须在根目录或唯一顶层目录（如 `fsr-0.7.7/`）中。拒绝链接、绝对路径、`..` 和根目录之外的文件。后台使用 `--adopt` 安装。HTTP 202 表示已开始，页面将在 8 秒后刷新。
- **D2K** 在两个平台上都使用自己的更新脚本。状态和发行说明来自 `update.json`。
- **usque** 需要安装或在 Entware 手动接管时生成的 `$FSR_ETC/usque.owned`。对于 32 位 `mipsle` 和 `mips`，FSR 从最新的 FSR 发行版下载 `usque-linux-<架构>-softfloat`（usque v5.0.0），并核对 `SHA256SUMS-usque-softfloat`、ABI 和启动结果。即使版本相同，安装程序也会替换由 FSR 管理的不兼容程序。ARM 和其他架构仍使用官方 ZIP 和 `checksums.txt`。重启失败时，更新程序会恢复原程序。外部隧道由原管理者更新。
- **SmartDNS** 必须已安装。FSR 比较执行 `opkg update` 和 `opkg upgrade smartdns` 或 `apk update` 和 `apk upgrade smartdns` 前后的版本。在本地模式还会执行 `smartdns-sync.sh apply` 并验证自身进程的 UDP 套接字。若存在其他实例或 OpenWrt 启用了系统 SmartDNS，请手动更新。

FSR 在 `$FSR_RUN/prev-fsr` 保存程序快照。面板须在 10 秒内返回 HTTP 200 以及包含 `ok: true` 和预期版本的 JSON。空响应、版本错误或安装失败会触发恢复及再次检查。更新窗口从 `action=status` 的 `fsr_update` 显示目标版本、时间和结果。安装期间仍可诊断和确认连接。

若出现 `recovery_failed`，通过 SSH 查看 `$FSR_RUN/updater.log`，重启前复制 `$FSR_RUN/prev-fsr`。默认目录 `/tmp/fsr-run` 是临时目录。

在 `/opt/share/fsr/scripts` 或 OpenWrt 的 `/usr/share/fsr/scripts` 中选择一条命令。更新前会备份设置。`$FSR_RUN/update.lock` 防止面板、CLI、守护程序及网络钩子发生冲突。

`sh updater.sh fsr` · `sh updater.sh usque` · `sh updater.sh smartdns`

**网络回滚**在原标签页未能于 60 秒内通过 `arm_token` 确认连通性时恢复检查点设置。请在原标签页等待确认。也可在“回滚”中手动选取备份。此定时器独立于程序恢复，保持 D2K 和 SmartDNS 版本不变。

</details>

<details>
<summary><strong>内存方案与验证状态</strong></summary>

FSR 使用 POSIX sh、jq 和 lighttpd 或 uhttpd。面板自身约占 1.5–2 MB 内存。安装时选择方案，实际用量取决于运行的服务。`GOMEMLIMIT` 是 Go 的软限制。Lite 建议在 Entware 存储上配置 256–512 MB 交换空间。

| 方案 | 路由器内存 | 目标配置 |
| --- | --- | --- |
| Lite | 128 MB | zram + D2K + WARP · `GOMEMLIMIT=12M` · Telegram 默认使用 WARP |
| Standard | 256 MB | D2K + WARP · `GOMEMLIMIT=16M` · Telegram 默认使用 WARP |
| Full | 512+ MB | 全部模块，Telegram 可走 WARP 或 d2ktg · `GOMEMLIMIT=24M` |

Netcraze Titan SE 的结果来自此前实机测试。v0.7.7 在隔离的 Linux 网络中验证，并通过 QEMU 虚拟路由器测试 OpenWrt 24.10.8（opkg）和 25.12.7（apk）。

| 组件 | 状态 |
| --- | --- |
| 面板、PWA、主题和 D2K | 此前已在 Netcraze Titan SE 实机测试 |
| WARP 路由、Fail-Open、端口选择 | 此前已在 Netcraze Titan SE 实机测试 |
| 外部 DNS、独立 SmartDNS（约 7.5 MB VmRSS） | 此前已在 Netcraze Titan SE 实机测试 |
| 解析器、CSRF、回滚、规则和备份自动测试 | 78/78 · `sh` + `busybox sh` |
| 128/256 MB 负载 | 待实机验证 |
| 局域网自动使用本地 DNS | 需手动设置 53 端口转发 |

</details>

<details>
<summary><strong>命令、卸载与发行包构建</strong></summary>

| 命令 | 操作 |
| --- | --- |
| `fsr status` | 状态 |
| `fsr selfcheck` | 运行 15 项检查 |
| `fsr sync` | 应用路由 |
| `fsr backup` | 创建备份 |
| `fsr rollback` | 恢复最近备份 |
| `fsr restart` | 重启面板 |

**卸载。** 选择一条命令。Entware 上 `--with-usque` 会额外移除 FSR 安装的 `/opt/sbin/usque`。OpenWrt 同时移除受管的 WARP 配置。从 v0.1.0 升级时请手动检查 `S80lighttpd` 的原始状态，FSR 会保留该服务。

| 平台 | 示例 |
| --- | --- |
| Entware | `sh /opt/share/fsr/uninstall.sh` |
| Entware + usque | `sh /opt/share/fsr/uninstall.sh --with-usque` |
| OpenWrt | `sh /usr/share/fsr/uninstall.sh` |

FSR 停止自己的服务并清理记录的路由、钩子和受管的 `S97usque`。停止或清理失败时会保留脚本以便重试。手动安装的 `opera-proxy`、外部隧道、D2K、AdGuard Home 和第三方 SmartDNS 会保留。

**从仓库构建。** 脚本从 `scripts/lib.sh` 读取版本，按清单打包并使用更新程序的验证器测试解压。输出为 `dist/fsr-v0.7.7.tar.gz` 和 `dist/SHA256SUMS`。

```sh
sh scripts/build-release.sh && (cd dist && sha256sum -c SHA256SUMS)
```

</details>

<details>
<summary><strong>诊断、命令行和许可</strong></summary>

“传输与限制”可选择 FSR 或 SmartDNS 空闲端口、查看进程和切换内存方案。日志支持按 FSR、usque、D2K 筛选、暂停、详细记录和清空。FSR 和 GitHub 诊断通过 POST 生成报告，在本地掩盖 IPv6、MAC、WAN IPv4 和敏感信息。下载或分享前请先检查预览。

参见 [warp-cli 的参数和构建说明](tools/warp-cli/README.md)。手动检查也可使用 `warp_migrate_test`。面板响应不会返回配置内容或代理凭据。

**免责声明**

**FSR** 依据 MIT 许可证按“原样”（AS IS）提供，仅用于学习、研究及本地自有路由器的网络管理。用户需自行遵守当地法律法规、做好配置备份并对设备变更承担全部责任。作者不对网络中断或第三方组件（`D2K`、`usque`、`SmartDNS`、`opera-proxy`）负责。

</details>

[MIT](LICENSE) · [SECURITY](SECURITY.md) · [CHANGELOG](CHANGELOG.md) · [CONTRIBUTING](CONTRIBUTING.md) · [THIRD_PARTY_NOTICES](THIRD_PARTY_NOTICES.md)
