<div dir="rtl">

# FSR — Free Smart Router (DPI · DNS · WARP)

<p align="center" dir="ltr">
  <a href="README.md">Русский</a> ·
  <a href="README.en.md">English</a> ·
  <a href="README.zh.md">简体中文</a> ·
  <strong>العربية</strong> ·
  <a href="README.fa.md">فارسی</a>
</p>

> [!IMPORTANT]
> **إخلاء مسؤولية:** يُقدَّم برنامج **FSR** «كما هو» (*AS IS*) بموجب رخصة MIT للأغراض التعليمية والبحثية وإدارة الشبكة المحلية على جهاز التوجيه الخاص بك فقط. يتحمل المستخدم وحده كامل المسؤولية عن الامتثال للقوانين المعمول بها وعمل نسخ احتياطية وأي تعديلات على إعدادات الراوتر. لا يتحمل المؤلف أي مسؤولية عن انقطاع الاتصال أو عمل المكونات الخارجية (`D2K`، `usque`، `SmartDNS`، `opera-proxy`).

**FSR (Free Smart Router)** هي لوحة تحكم ويب مجانية تعمل محلياً دون إنترنت ودون Python لإدارة أدوات الشبكة على راوترات **Keenetic / Netcraze (Entware)** و**OpenWrt 23.05 / 24.10 (`opkg`، دعم تجريبي)**.

تجمع اللوحة إدارة **D2K** و**Cloudflare WARP MASQUE (`usque`)** و**DNS / SmartDNS** ووكيل **Opera Proxy** الاحتياطي وتشخيص الشبكة والتوجيه الانتقائي للخدمات والأجهزة والنسخ الاحتياطي والتراجع التلقائي خلال 60 ثانية — مباشرة على الراوتر دون اشتراكات مدفوعة أو VPS خارجي.

- **خفيفة جداً دون Python:** `lighttpd` (أو `uhttpd` على OpenWrt) + POSIX `sh` + `jq` (حوالي 1.5–2 ميجابايت RAM).
- **واجهة محلية بـ 5 لغات (مع دعم RTL الكامل):** الروسية، الإنجليزية، الصينية، العربية، والفارسية.
- يتيح **FSR `v0.4.4`** تحديد اسم SNI لاتصال WARP من اللوحة أو ترك تبديله تلقائيًا عند فشل الاتصال. تُجرى الاختبارات الـ52 على كل من POSIX sh وBusyBox sh. شغّل `sh install.sh --dry-run` قبل التثبيت.

---

## أبرز المزايا

1. **توجيه انتقائي عبر Cloudflare WARP (`usque`):** توجيه YouTube وIPTV وTelegram أو قوائمك الخاصة عبر نفق WARP المجاني مع مراقبة حية (`watchdog`)، تفعيل *Fail-Open* عند التعطل، التبديل بين HTTP/3 وHTTP/2، والبحث عن عقد ومنافذ عاملة.
2. **تجاوز DPI المباشر (`D2K` على Keenetic):** يبقي المواقع العادية خارج النفق مع عرض حي لعمليات البحث والعائلات.
3. **DNS وSmartDNS معزول:** يحترم خادم DNS الخارجي (مثل AdGuard Home) دون تعديله، أو يشغّل نسخة معزولة من SmartDNS على `127.0.0.1:5354`.
4. **مسار Opera Proxy الاحتياطي (EU / AM / AS)** عند تثبيت Opera Proxy يحاول FSR إضافة `hev-socks5-tunnel` عبر `opkg`. عند توفر SOCKS5 وTUN يمرّر `opera0` اتصالات TCP للمواقع المحددة من جميع أجهزة الشبكة عدا الأجهزة المستثناة. لا يدعم UDP أو QUIC. يعود المسار التلقائي إلى WARP عند تعافيه ويبقى الاختيار اليدوي فعّالاً. إذا تعذّر تشغيل النفق يتوفر فقط وكيل HTTP محلي على الموجّه عبر `127.0.0.1:18080`.
5. **اختبار دولة الخروج لـ WARP (تجريبي — `tools/warp-cli`):** اختبار الهجرة عبر وسيط UDP SOCKS5 مؤقت والتحقق من `loc` و`colo` و`warp`.
6. **أمان واسترجاع موثوق:** فحص مسبق `--dry-run`، تراجع تلقائي خلال 60 ثانية (`arm_token`)، نقاط استعادة يدوية، حماية CSRF ديناميكية، وتقارير تشخيص تخفي البيانات الحساسة تلقائياً.

**تشخيص وكيل Opera**. تعرض البطاقة المرحلة الحالية وآخر 8 أحداث من السجل الخاص `$FSR_RUN/opera-last.log` الذي يحتفظ بما يصل إلى 30 حدثًا بعد تنقيتها. جرّب منطقة أخرى إذا لم تستجب الخوادم خلال 12 ثانية أو أعادت واجهة Opera الرمز 801. يميّز التشخيص بين انشغال المنفذ 18080 وتعذّر إنشاء نفق `opera0`. إذا تعذّر تغيير المنطقة، تشير الرسالة إلى المنطقة التي حاولت الاتصال بها حتى بعد استعادة الاتصال السابق.

عند فشل اختبار WARP أو YouTube أو ظهور تحذير بأن عدد قواعد التوجيه صفر، يمكنك تثبيت الوكيل الاحتياطي أو تفعيله من الفحص الذاتي. يتطلّب التفعيل خطوة مستقلة بعد التثبيت. إذا كان FSR يدير `usque`، يمكنك فحص 54 زوجًا من العناوين والمنافذ ثم اختيار تطبيق النتيجة.

تعرض بطاقة نقطة اتصال WARP في إعدادات النقل والحدود بوضع الخبير اسم SNI النشط. اختر نطاقًا من القائمة أو أدخل نطاقًا مخصّصًا وطبّق التغيير لتثبيت `USQUE_SNI`. في الوضع الافتراضي ينتقل مراقب الاتصال بعد كل فحصين فاشلين متتاليين إلى الاسم التالي، بدءًا من `www.google.com` ثم `ya.ru` ثم الاسم الافتراضي. بعد تغيير SNI أعد فحص نقاط الاتصال (٩ عناوين × ٦ منافذ).

---

## التثبيت على Keenetic / Netcraze (Entware)

### الطريقة أ: عبر GitHub (منفذ SSH `222`)

<div dir="ltr">

```sh
opkg update && opkg install git-http ca-bundle
rm -rf /tmp/fsr-src && git clone --branch v0.4.4 https://github.com/Dens777666555/fsr.git /tmp/fsr-src
sh /tmp/fsr-src/install.sh --dry-run
sh /tmp/fsr-src/install.sh
```

</div>

### الطريقة ب: من أرشيف الإصدار مع التحقق من SHA-256
نزّل **`fsr-v0.4.4.tar.gz`** و**`SHA256SUMS`** من [صفحة الإصدار v0.4.4](https://github.com/Dens777666555/fsr/releases/tag/v0.4.4)، انسخهما إلى `/tmp/` ثم نفّذ:

<div dir="ltr">

```sh
cd /tmp && sha256sum -c SHA256SUMS && mkdir -p /tmp/fsr-src && tar -xzf fsr-v0.4.4.tar.gz -C /tmp/fsr-src && sh /tmp/fsr-src/install.sh
```

</div>

افتح اللوحة داخل شبكتك المحلية فقط (لا تفتح المنفذ `8095` للإنترنت):

<div dir="ltr">

```text
http://192.168.1.1:8095
```

</div>

### الترقية اليدوية عبر SSH من إصدار سابق

على أجهزة Keenetic أو Netcraze المزودة بنظام Entware، ضع الإصدار v0.4.4 في `/tmp/fsr-src`. لنقل إدارة `S97usque` الحالي إلى FSR استخدم الأمرين التاليين بدلاً من التثبيت المعتاد. يعرض الأول خطة التنفيذ فقط.

<div dir="ltr">

```sh
sh /tmp/fsr-src/install.sh --takeover-usque --dry-run
sh /tmp/fsr-src/install.sh --takeover-usque
```

</div>

يحفظ FSR نسخة من `S97usque` وبرامج الربط وملف `fsr.conf` قبل نقل الإدارة. تبقى ملفات usque التنفيذية وملف الإعدادات وD2K وخدمة AdGuard Home الخارجية دون تغيير. للإبقاء على الإدارة الخارجية استخدم `--adopt` بشكل منفصل. يعمل وضعا Opera أيضاً مع نفق WARP خارجي.

## OpenWrt 23.05 / 24.10 (تجريبي)

الدعم التجريبي يشمل **OpenWrt 23.05 و24.10** باستخدام `opkg` و`procd` و`fw4` (`nftables`). **لا يُدعم OpenWrt 25.12 (`apk`) حالياً.**

<div dir="ltr">

```sh
sh install.sh --dry-run
sh install.sh
fsr status
fsr selfcheck
```

</div>

## إزالة التثبيت

<div dir="ltr">

```sh
sh /opt/share/fsr/uninstall.sh   # Keenetic / Entware
sh /usr/share/fsr/uninstall.sh   # OpenWrt
```

</div>

للتفاصيل الكاملة راجع [README.md](README.md) و[SECURITY.md](SECURITY.md) و[CHANGELOG.md](CHANGELOG.md).

</div>
