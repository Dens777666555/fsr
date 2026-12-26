<div dir="rtl">

# FSR — Free Smart Router (DPI · DNS · WARP)

<p align="center" dir="ltr">
  <a href="README.md">Русский</a> ·
  <a href="README.en.md">English</a> ·
  <a href="README.zh.md">简体中文</a> ·
  <a href="README.ar.md">العربية</a> ·
  <strong>فارسی</strong>
</p>

> [!IMPORTANT]
> **سلب مسئولیت:** نرم‌افزار **FSR** تحت مجوز MIT و «همان‌گونه که هست» (*AS IS*) صرفاً برای اهداف آموزشی، پژوهشی و مدیریت محلی تجهیزات شبکه شخصی شما ارائه می‌شود. مسئولیت رعایت قوانین جاری، تهیه نسخه پشتیبان و هرگونه تغییر در تنظیمات روتر بر عهده کاربر است. نویسنده مسئولیتی در قبال قطعی اتصال یا عملکرد اجزای شخص ثالث (`D2K`، `usque`، `SmartDNS`، `opera-proxy`) ندارد.

**FSR (Free Smart Router)** یک پنل وب رایگان، آفلاین و بدون نیاز به Python برای مدیریت ابزارهای شبکه روی روترهای **Keenetic / Netcraze (Entware)** و **OpenWrt 23.05 / 24.10 (`opkg`، آزمایشی)** است.

این پنل مدیریت **D2K**، **Cloudflare WARP MASQUE (`usque`)**، **DNS / SmartDNS**، پروکسی پشتیبان **Opera Proxy**، عیب‌یابی شبکه، مسیریابی انتخابی سرویس‌ها و دستگاه‌ها، پشتیبان‌گیری و بازگشت خودکار ۶۰ ثانیه‌ای را مستقیماً روی روتر شما یکپارچه می‌کند — بدون اشتراک پولی و بدون نیاز به VPS.

- **بسیار سبک و بدون Python:** `lighttpd` (یا `uhttpd` در OpenWrt) + POSIX `sh` + `jq` (حدود ۱.۵ تا ۲ مگابایت RAM).
- **رابط آفلاین ۵ زبانه (با پشتیبانی کامل RTL):** روسی، انگلیسی، چینی ساده، عربی و فارسی.
- **نسخه `v0.4.0`:** نمایشگر واقعی سه‌حالته وضعیت WARP، جستجوی خودکار گره/پورت فعال WARP، نصب یک‌کلیکی و پشتیبانی خودکار Opera Proxy، تست آزمایشی کشور خروجی با `warp-cli` و ۴۴/۴۴ تست خودکار. پیش از نصب حتماً `sh install.sh --dry-run` را اجرا کنید.

---

## قابلیت‌های کلیدی

1. **مسیریابی انتخابی از طریق Cloudflare WARP (`usque`):** هدایت YouTube، IPTV، Telegram یا لیست‌های سفارشی از طریق تونل رایگان WARP با پایش زنده (`watchdog`)، فعال‌سازی خودکار *Fail-Open* هنگام قطعی، جابه‌جایی HTTP/3 ↔ HTTP/2 و یافتن گره/پورت جایگزین.
2. **عبور مستقیم DPI (`D2K` روی Keenetic):** ترافیک عادی را از تونل جدا نگه می‌دارد و پیشرفت جستجو و خانواده‌های دامنه را زنده نمایش می‌دهد.
3. **DNS و SmartDNS ایزوله:** تنظیمات DNS خارجی (مانند AdGuard Home) را بدون تغییر حفظ می‌کند یا یک نمونه مستقل SmartDNS روی `127.0.0.1:5354` اجرا می‌نماید.
4. **پروکسی پشتیبان Opera Proxy (`EU / AM / AS`):** نصب یک‌کلیکی با بررسی ELF و SHA-256 و قابلیت فعال‌سازی خودکار هنگام Fail-Open شدن WARP (`http://127.0.0.1:18080`).
5. **تست کشور خروجی WARP (آزمایشی — `tools/warp-cli`):** آزمایش مهاجرت QUIC با واسطه موقت UDP SOCKS5 و نمایش مقدار واقعی `loc`، `colo` و `warp`.
6. **ایمنی و بازگردانی مطمئن:** بررسی پیش‌نیازها با `--dry-run`، بازگشت خودکار ۶۰ ثانیه‌ای (`arm_token`)، نقاط بازیابی دستی، محافظت CSRF پویا و گزارش عیب‌یابی با پنهان‌سازی اطلاعات حساس.

---

## نصب روی Keenetic / Netcraze (Entware)

### روش الف: نصب از GitHub (پورت SSH `222`)

<div dir="ltr">

```sh
opkg update && opkg install git-http ca-bundle
rm -rf /tmp/fsr-src && git clone --branch v0.4.0 https://github.com/Dens777666555/fsr.git /tmp/fsr-src
sh /tmp/fsr-src/install.sh --dry-run
sh /tmp/fsr-src/install.sh
```

</div>

### روش ب: نصب از آرشیو انتشار با بررسی SHA-256
فایل‌های **`fsr-v0.4.0.tar.gz`** و **`SHA256SUMS`** را از [صفحه انتشار v0.4.0](https://github.com/Dens777666555/fsr/releases/tag/v0.4.0) دریافت کرده، در `/tmp/` کپی کنید و اجرا نمایید:

<div dir="ltr">

```sh
cd /tmp && sha256sum -c SHA256SUMS && mkdir -p /tmp/fsr-src && tar -xzf fsr-v0.4.0.tar.gz -C /tmp/fsr-src && sh /tmp/fsr-src/install.sh
```

</div>

پنل را فقط در شبکه محلی باز کنید (هرگز پورت `8095` را به اینترنت باز نکنید):

<div dir="ltr">

```text
http://192.168.1.1:8095
```

</div>

## OpenWrt 23.05 / 24.10 (آزمایشی)

پشتیبانی آزمایشی مخصوص شاخه‌های **OpenWrt 23.05 و 24.10** با `opkg`، `procd` و `fw4` (`nftables`) است. **OpenWrt 25.12 (مبتنی بر `apk`) فعلاً پشتیبانی نمی‌شود.**

<div dir="ltr">

```sh
sh install.sh --dry-run
sh install.sh
fsr status
fsr selfcheck
```

</div>

## حذف کامل

<div dir="ltr">

```sh
sh /opt/share/fsr/uninstall.sh   # Keenetic / Entware
sh /usr/share/fsr/uninstall.sh   # OpenWrt
```

</div>

مستندات کامل‌تر را در [README.md](README.md)، سیاست امنیت را در [SECURITY.md](SECURITY.md) و تاریخچه تغییرات را در [CHANGELOG.md](CHANGELOG.md) ببینید.

</div>
