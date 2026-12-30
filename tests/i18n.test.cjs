// Development only. No packages or network access needed.
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const read = file => fs.readFileSync(path.join(__dirname, "..", file), "utf8");
const html = read("www/index.html");
const source = read("www/i18n.js");
const languages = ["ru", "en", "zh", "ar", "fa"];

function load(language, saved, blocked = false) {
  const root = {};
  const storage = { fsr_lang: saved };
  const context = {
    document: { documentElement: root },
    navigator: { language },
    window: {},
    get localStorage() {
      if (blocked) throw new Error("storage denied");
      return {
        getItem: key => storage[key],
        setItem: (key, value) => { storage[key] = value; }
      };
    }
  };
  vm.runInNewContext(source, context);
  return { ...context.window.FSRI18n, root, storage };
}

test("saved language, browser locale, fallback, direction and unavailable storage", () => {
  assert.equal(load("ar-EG", "en").root.lang, "en");
  assert.equal(load("zh-Hant-TW", "invalid").root.lang, "zh");
  assert.equal(load("de-DE").root.lang, "ru");
  const panel = load("en-US");
  panel.select("ar");
  assert.equal(panel.storage.fsr_lang, "ar");
  assert.equal(panel.root.dir, "rtl");
  panel.select("ru");
  assert.equal(panel.root.dir, "ltr");
  const blocked = load("ar-SA", undefined, true);
  assert.equal(blocked.root.dir, "rtl");
  blocked.select("zh");
  assert.equal(blocked.root.lang, "zh");
});

test("Persian locale, saved choices and bidirectional values survive language changes", () => {
  const select = html.match(/<select id="langSelect"[\s\S]*?<\/select>/)[0];
  assert.match(select, /<option value="fa" lang="fa">فارسی<\/option>/);
  assert.doesNotMatch(html, /\[lang=["']ar["']\]/);
  assert.equal(load("fa-IR", "en").root.dir, "ltr");
  assert.equal(load("en", "fa").root.dir, "rtl");
  for (const locale of ["fa", "fa-IR", "FA_ir"]) {
    const panel = load(locale, "invalid", true);
    assert.equal(panel.root.lang, "fa");
    assert.equal(panel.root.dir, "rtl");
    assert.equal(panel.t("language"), "زبان");
    assert.equal(panel.t("autopilot"), "خودکار");
  }
  const panel = load("en");
  for (const lang of ["fa", "ar", "zh", "fa", "ru", "en"]) {
    panel.select(lang);
    assert.equal(panel.storage.fsr_lang, lang);
    const rtl = lang === "ar" || lang === "fa";
    assert.equal(panel.root.dir, rtl ? "rtl" : "ltr");
    const addr = "127.0.0.1:5354";
    const detail = panel.t("help_dns_local", addr);
    assert.ok(detail.includes(rtl ? "\u2068" + addr + "\u2069" : addr));
    if (!rtl) assert.doesNotMatch(detail, /[\u2068\u2069]/);
  }
});

test("external DNS diagnosis and badge do not infer a provider from the address", () => {
  const ip = "10.0.2.3";
  const label = "через " + ip + " (внешний DNS)";
  assert.match(read("scripts/selfcheck.sh"), /через \$EXTERNAL_DNS_IP \(внешний DNS\)/);
  assert.match(html, /id="sdMode-external"[^]*?data-i18n="externalBadge"/);
  for (const data of [html, source]) {
    assert.doesNotMatch(data.split("\n").filter(line => !line.includes("externalDesc")).join("\n"), /adguard/i);
  }
  const labels = ["Внешний", "External", "外部", "خارجي", "خارجی"];
  for (const [index, lang] of languages.entries()) {
    const p = load(lang);
    assert.equal(p.t("externalBadge"), labels[index]);
    assert.match(p.t("externalDesc"), /AdGuard Home/);
    const result = p.check({id:"dns", detail:label});
    assert.equal(result.detail, p.t("viaExternal", ip));
    assert.equal(p.message("ошибка ответа (" + label + ")"), p.t("answerError", result.detail));
    if (["ar", "fa"].includes(lang)) assert.ok(result.detail.includes("\u2068" + ip + "\u2069"));
  }
});

test("offline script, installer, dictionary coverage and matching placeholders", () => {
  assert.match(html, /<script src="\/i18n\.js(?:\?[^"]*)?"><\/script>/);
  assert.doesNotMatch(html, /<(?:script|link)\b[^>]+(?:src|href)="(?:https?:)?\/\//i);
  assert.match(read("install.sh"), /cp .*"\$SRC_DIR\/www\/i18n\.js".*"\$FSR_WWW\/"/);
  const keys = new Set();
  const persian = load("fa");
  const slots = s => (s.match(/\{\d+\}/g) || []).sort();
  for (const [, key, json] of source.matchAll(/^\s*(\w+): (\[".*"\]),$/gm)) {
    const row = JSON.parse(json);
    assert.ok(!keys.has(key), "duplicate key " + key);
    keys.add(key);
    assert.equal(row.length, languages.length, key);
    assert.equal(persian.t(key), row[4], key);
    if (!["tspu", "platformOpenWrt", "platformKeenetic", "settingState"].includes(key)) {
      assert.match(row[4], /[\u0621-\u063a\u0641-\u0648پچژگکی۰-۹]/u, "missing Persian text for " + key);
    }
    for (const value of row) {
      assert.ok(value.trim(), key);
      assert.deepEqual(slots(value), slots(row[0]), key);
    }
    for (const translated of row.slice(1)) assert.doesNotMatch(translated, /[а-яё]/i, key);
  }
  for (const [, key] of html.matchAll(/(?:data-i18n(?:-aria-label|-title|-placeholder)?=|\bt\()"(\w+)"/g)) {
    assert.ok(keys.has(key), "missing key " + key);
  }
  assert.equal(load("en").t("addedN", "$& <a>"), "Added: $& <a>");
});

test("every router check has a localized title and explanation selected by ID", () => {
  const script = read("scripts/selfcheck.sh");
  const ids = new Set(Array.from(script.matchAll(/add_check "(\w+)"/g), m => m[1]));
  assert.equal(ids.size, 15);
  for (const lang of languages) {
    const { check } = load(lang);
    for (const id of ids) {
      const result = check({ id, title: "old title", what: "old help", status: "warn" });
      assert.ok(result.title && result.what, id);
      assert.doesNotMatch(result.title + result.what, /old |check_|help_|\{\d+\}/, id);
      assert.equal(result.status, "warn");
      if (lang !== "ru") assert.doesNotMatch(result.title + result.what, /[а-яё]/i, id);
    }
    const local = check({ id: "dns", title: "Локальный SmartDNS", what: "127.0.0.1:5377" });
    assert.match(local.what, /127\.0\.0\.1:5377/);
    assert.notEqual(local.title, check({ id: "dns" }).title);
    assert.match(check({ id: "routes", title: "Маршруты туннеля (table 153)" }).title, /153/);
    assert.match(check({ id: "usque_iface", title: "Интерфейс usque7" }).title, /usque7/);
    const unknown = { id: "future", title: "extra", detail: "<router>" };
    assert.deepEqual(check(unknown), unknown);
  }
});

test("Opera Proxy, platform, CGI failures and uhttpd details in all five languages", () => {
  const raw = Array.from(read("www/cgi-bin/api.cgi").matchAll(/api_error "[^"]+" \w+ "([^"]+)"/g), m => m[1]);
  assert.ok(raw.length >= 8);
  const region = html.slice(html.indexOf('id="operaRegion"'),html.indexOf('id="operaScope"'));
  for (const lang of languages) {
    const { t, message, check } = load(lang);
    for (const code of ["EU", "AM", "AS"]) {
      assert.ok(region.includes('data-act="opera_region" data-v1="' + code + '"'));
      assert.ok(region.includes('data-i18n="opera' + code + '"'));
      assert.match(t("opera" + code), new RegExp("\\(" + {EU:"NL",AM:"US",AS:"SG"}[code] + "\\)"));
    }
    assert.match(t("platformOpenWrt"), /OpenWrt/);
    assert.match(t("platformKeenetic"), /Keenetic/);
    assert.match(t("operaInstall", "/usr/bin/opera-proxy"), /\/usr\/bin\/opera-proxy/);
    for (const text of raw) {
      if (lang !== "en") assert.notEqual(message(text), text, text);
    }
    const panel = check({id: "panel", detail: "uhttpd pid 333, порт 8095"});
    assert.match(panel.what, /uhttpd/);
    assert.match(panel.detail, /333.*8095/);
    if (lang !== "ru") assert.doesNotMatch(panel.detail, /порт/);
  }
});

const updateCode = html.slice(html.indexOf("      const esc ="), html.indexOf("      function fmtBytes")) +
  html.slice(html.indexOf("      const updateActions ="), html.indexOf("      window.checkAllUpdates ="));

test("full panel version and localized self-update results survive polling and language changes", () => {
  const version = read("scripts/lib.sh").match(/^FSR_VERSION=(.+)$/m)[1];
  assert.ok(html.includes('id="fsrVersion" dir="ltr">v' + version + '<'));
  assert.match(html, /id="updModal"[\s\S]*id="fsrUpdateResult"[^>]*role="status"/);
  const fields = { fsrVersion: {}, fsrUpdateResult: {}, fsrUpdateMessage: {}, fsrUpdateTime: {} };
  const { t, root, select } = load("ru");
  const render = vm.runInNewContext(updateCode + "\nrenderFsrStatus", {
    t, $: id => fields[id], document: { documentElement: root }
  });
  const ts = 1798300000;
  for (const lang of languages) {
    select(lang, false);
    for (const [state, key, flag] of [
      ["installed", "fsrInstalled", "ok"], ["rolled_back", "fsrRolledBack", "warn"],
      ["recovery_failed", "fsrRecoveryFailed", "fail"], ["installing", "fsrInstalling", "warn"],
      ["snapshot_failed", "fsrSnapshotFailed", "fail"]
    ]) {
      render({ version: "1.20.345", fsr_update: { state, version: "v2.0.1", ts } });
      assert.equal(fields.fsrVersion.textContent, "v1.20.345");
      assert.equal(fields.fsrUpdateResult.className, "sc-row " + flag);
      assert.equal(fields.fsrUpdateMessage.textContent, t(key, "v2.0.1"));
      assert.ok(fields.fsrUpdateMessage.textContent.includes("v2.0.1"));
      assert.equal(fields.fsrUpdateTime.textContent, new Date(ts * 1000).toLocaleString(lang));
    }
  }
  render({ ts, fsr_update: { state: "rolled_back", version: "<img src=x>" } });
  assert.equal(fields.fsrVersion.textContent, "v" + version);
  assert.equal(fields.fsrUpdateTime.textContent, "");
  assert.equal(fields.fsrUpdateMessage.textContent, t("fsrRolledBack", "<img src=x>"));
  assert.equal(fields.fsrUpdateMessage.innerHTML, undefined);
  for (const fsr_update of [null, { state: "unknown", version: "v2" }, { state: "installed" }]) {
    render({ fsr_update });
    assert.match(fields.fsrUpdateResult.className, /hidden/);
  }
});

test("component updates use localized, delegated buttons only for real offers", () => {
  const ids = ["fsr", "d2k", "usque", "smartdns"];
  const notes = [
    "Доступен релиз v1.2.3 на GitHub", "Не удалось проверить GitHub API", "Не удалось сравнить версии",
    "usque не установлен", "Нет совместимого архива usque с контрольной суммой",
    "Не удалось проверить обновления opkg", "Доступно обновление через opkg",
    "Доступно обновление D2K (release-a)", "Идёт установка обновления D2K...",
    "Не удалось проверить обновления D2K", "Перед обновлением usque", "Перед обновлением SmartDNS"
  ];
  for (const lang of languages) {
    const { t, message } = load(lang);
    const fields = { updList: {}, updSummary: {} };
    const render = vm.runInNewContext(updateCode + "\nrenderUpdates", { t, message, $: id => fields[id] });
    const items = ids.map(id => ({ id, name: id, available: true, current: "1", latest: "2", note: notes[0] }));
    render({ items });
    const content = fields.updList.innerHTML;
    assert.doesNotMatch(content, /onclick=/i);
    assert.deepEqual(Array.from(content.matchAll(/data-act="update_component" data-v1="(\w+)"/g), m => m[1]), ids);
    assert.equal(content.split(t("componentUpdate")).length, 5);
    render({items: [{...items[1], busy: true}]});
    assert.match(fields.updList.innerHTML, /data-v1="d2k"[^>]+disabled/);
    assert.match(html, /id="btnD2kInstallHero"[^>]+data-act="install_d2k"/);
    assert.match(t("panelUpdating"), /[8۸]/);
    assert.match(t("componentUpdated", "SmartDNS"), /SmartDNS/);
    render({ items: [{...items[0], available: "true", failed: true}, {...items[1], available: false},
      {...items[2], available: 1}, {...items[3], id: "other"}] });
    assert.doesNotMatch(fields.updList.innerHTML, /<button/);
    assert.equal(fields.updSummary.textContent, t("partialCheck"));
    if (lang !== "ru") {
      for (const text of notes) assert.doesNotMatch(message(text), /[а-яё]/i, text);
    }
  }
});

function updatePanel(lang) {
  const { t, message } = load(lang);
  const fields = { updList: {}, updSummary: {}, d2kTabUpdate: {}, d2kHeroUpdate: {} };
  const buttons = Array.from({ length: 2 }, () => ({ dataset: {}, classList: { toggle() {} } }));
  const items = [{ id: "d2k", name: "D2K", available: false }];
  const actions = [];
  const panel = vm.runInNewContext(updateCode + "\n({syncD2kUpdate, installComponent, d2kUpdateInfo})", {
    t, message, lastUpdates: { items }, $: id => fields[id], document: { querySelectorAll: () => buttons },
    confirm: () => true, poll: () => actions.push("poll"), toast: text => actions.push(text),
    apiPost: async action => { actions.push(action); return { ok: true, started: true }; }
  });
  const views = () => [fields.updList, fields.d2kTabUpdate, fields.d2kHeroUpdate].map(el => el.innerHTML);
  return { ...panel, t, fields, buttons, actions, views };
}

test("D2K notes and results are safe and consistent in the modal and both cards", () => {
  for (const id of ["updTitle", "updSummary", "d2kHeroUpdate", "d2kTabUpdate"]) {
    assert.equal(html.split('id="' + id + '"').length, 2, id);
  }
  const latest = { release_id: "r2", version: "v2.0", notes: '<img src="x"> &\n fixes' };
  const initial = { current: "r1", latest, last_ok: false, last_utc: 0, last_message: "", install_seq: 0 };
  const failed = { ...initial, last_utc: 10, last_message: "<script>bad()</script>" };
  for (const lang of languages) {
    const { t, syncD2kUpdate: sync, d2kUpdateInfo: info, views, buttons, fields } = updatePanel(lang);
    sync(initial);
    for (const view of views()) {
      assert.ok(view.includes(t("d2kChanges")));
      assert.ok(!view.includes(t("d2kInstallFailed")));
      assert.match(view, /&lt;img src=&quot;x&quot;&gt; &amp; fixes/);
    }
    sync({ ...failed, busy: "installing", available: false });
    assert.match(fields.updList.innerHTML, /data-v1="d2k"[^>]+disabled/);
    assert.ok(fields.updList.innerHTML.includes(t("d2kInstalling")));
    assert.ok(buttons.every(b => b.disabled && b.textContent === t("d2kInstalling")));
    sync(failed);
    for (const view of views()) {
      assert.ok(view.includes(t("d2kInstallFailed")));
      assert.doesNotMatch(view, /<(script|img)/i);
      assert.match(view, /&lt;script&gt;bad\(\)&lt;\/script&gt;/);
    }
    assert.ok(buttons.every(b => !b.disabled));
    const success = { current: "r2", latest, last_ok: true, available: true };
    sync(success);
    for (const view of views()) assert.ok(view.includes(t("d2kInstalled", "v2.0")));
    assert.doesNotMatch(fields.updList.innerHTML, /<button/);
    assert.equal(info({ ...success, latest: { release_id: "r2" } }).version, "r2");
    for (const change of [{ current: "r1" }, { current: "" }, { latest: { version: "r2" } },
      { last_ok: "true" }, { last_ok: false }, { latest: null, current: "" }]) {
      assert.notEqual(info({ ...success, ...change }, "r2").phase, "installed");
    }
    assert.equal(info({ latest: { notes: ["first", "second"] } }).notes, "first second");
    assert.equal(info({ latest: { notes: "💡".repeat(221) } }).notes, "💡".repeat(219) + "…");
  }
});

test("D2K waits for fresh status, blocks duplicate posts and recognizes a fast retry", async () => {
  const { t, syncD2kUpdate: sync, installComponent: install, actions, buttons, views } = updatePanel("fa");
  const failure = { current: "a", latest: { release_id: "b" }, last_ok: false,
    last_message: "offline", last_utc: 25, install_seq: 1 };
  sync(failure);
  await install("d2k");
  sync(failure);
  assert.ok(buttons.every(b => b.disabled && b.textContent === t("d2kWaiting")));
  await install("d2k", true);
  assert.deepEqual(actions, ["d2k_update_install", "poll"]);
  sync({ ...failure, install_seq: 2 });
  assert.ok(views().every(view => view.includes("offline")));
  await install("d2k", true);
  sync({ ...failure, busy: "installing" });
  sync(null);
  assert.ok(buttons.every(b => b.disabled));
  sync({ ...failure, current: "b", last_ok: true, install_seq: 3 });
  assert.ok(views().every(view => view.includes(t("d2kInstalled", "b")) && !view.includes("offline")));
  assert.deepEqual(actions, ["d2k_update_install", "poll", "d2k_update_install", "poll"]);
});

test("CGI errors and probe details are translated for display without changing raw values", () => {
  const errors = Array.from(read("www/cgi-bin/api.cgi").matchAll(/"error":"([^"]+)"/g),
    m => m[1].replace("%s", "8080"));
  assert.ok(errors.length);
  for (const lang of languages.slice(1)) {
    const { message, check } = load(lang);
    for (const raw of errors) {
      assert.doesNotMatch(message(raw), /[а-яё]/i, raw);
      if (lang !== "en") assert.notEqual(message(raw), raw);
    }
    const raw = { id: "youtube", detail: "HTTP 204 за 42 мс (медленно)" };
    assert.match(check(raw).detail, /42/);
    assert.doesNotMatch(check(raw).detail, /[а-яё]/i);
    assert.equal(raw.detail, "HTTP 204 за 42 мс (медленно)");
    const probe = message("обрыв / таймаут (HTTP 000, rc=28, 500 мс)");
    assert.doesNotMatch(probe, /[а-яё]/i);
    assert.match(probe, /000.*28.*500/);
    assert.equal(message("example.org"), "example.org");
  }
});

// Execute the same network and rendering functions as the offline panel.
const confirmCode = html.slice(html.indexOf("      async function apiPost"), html.indexOf("      function updateSpark"));
function confirmation() {
  const events = {}, beacons = [], calls = [], timers = new Map(), notices = [];
  const env = {
    netConfirmTimer: null, pendingConfirm: null, csrfToken: "before", isOpenWrt: false,
    setTimeout(fn, delay) { timers.set(delay, fn); return delay; },
    clearTimeout(delay) { timers.delete(delay); },
    t: id => id, toast: id => notices.push(id),
    window: { addEventListener(name, fn) { events[name] = fn; } },
    navigator: { sendBeacon(url, data) { beacons.push({ url, data }); return true; } },
    Blob, sessionStorage: { setItem(key, value) { env.saved = [key, value]; } },
    status: { ok: true, rollback_armed: true, csrf_token: "fresh" },
    response: { ok: true, confirmed: true },
    fetch: async (url, options) => {
      calls.push({ url, ...options });
      return { ok: true, json: async () => options.method === "POST" ? env.response : env.status };
    }
  };
  const panel = vm.runInNewContext(confirmCode + "\n({scheduleNetConfirm, apiPost})", env);
  async function tick(delay) {
    assert.ok(timers.has(delay), "missing timer " + delay);
    const fn = timers.get(delay);
    timers.delete(delay);
    await fn();
  }
  return { ...panel, calls, beacons, events, timers, notices, env, tick };
}

test("only a successful initiating-tab probe enables the JSON beacon or keepalive fallback", async () => {
  for (const status of [null, { ok: false }, { ok: true, rollback_armed: true }, { ok: true, rollback_armed: false, csrf_token: "x" }]) {
    const p = confirmation();
    p.env.status = status;
    p.scheduleNetConfirm("change");
    p.events.pagehide();
    await p.tick(1200);
    p.events.pagehide();
    assert.equal(p.beacons.length, 0);
    assert.equal(p.calls.length, 1);
    assert.equal(p.timers.size, 0);
  }
  for (const queued of [false, true]) {
    const p = confirmation();
    if (!queued) p.env.navigator.sendBeacon = () => false;
    p.scheduleNetConfirm("old");
    await p.tick(1200);
    p.scheduleNetConfirm("current");
    p.events.pagehide();
    assert.equal(p.beacons.length, 0);
    await p.tick(1200);
    p.events.pagehide();
    p.events.pagehide();
    assert.equal(p.timers.size, 0);
    const posts = p.calls.filter(c => c.method === "POST");
    assert.equal(p.beacons.length, queued ? 1 : 0);
    assert.equal(posts.length, queued ? 0 : 1);
    const delivery = queued ? p.beacons[0] : posts[0];
    assert.equal(delivery.url, "/cgi-bin/api.cgi?action=confirm_net");
    assert.deepEqual(JSON.parse(queued ? await delivery.data.text() : delivery.body),
      { token: "current", csrf_token: "fresh", beacon: true });
    if (queued) assert.equal(delivery.data.type, "application/json");
    else assert.equal(delivery.keepalive, true);
    assert.equal(p.notices.length, 0);
  }
});

test("1200 + 800 ms confirmation uses new CSRF, respects port and version handoffs", async () => {
  const p = confirmation();
  p.scheduleNetConfirm("token");
  await p.tick(1200);
  await p.tick(800);
  assert.match(p.calls[0].url, /action=status&lite=1&confirm_probe=1$/);
  assert.equal(p.calls[1].headers["X-FSR-Token"], "fresh");
  assert.deepEqual(JSON.parse(p.calls[1].body), { token: "token" });
  assert.deepEqual(p.notices, ["reachable"]);
  p.events.pagehide();
  assert.equal(p.beacons.length, 0);
  p.env.response = { ok: true, armed: true, arm_token: "a", service: "fsr", redirect_url: "http://router:9090" };
  await p.apiPost("set_port", {});
  assert.equal(p.timers.size, 0);
  p.env.response = { ok: true, armed: true, arm_token: "b", started: true };
  await p.apiPost("fsr_update_install", {});
  assert.deepEqual(p.env.saved, ["fsr_update_arm", "b"]);
  assert.equal(p.timers.size, 0);
  p.env.response = { ok: false, armed: true, arm_token: "failed" };
  await p.apiPost("warp_apply", {});
  assert.equal(p.timers.size, 0);
});

const transportCode = html.slice(html.indexOf("      function setModCard"), html.indexOf("      function render(data"));
const reportCode = html.slice(html.indexOf("      function renderSelfcheckResult"), html.indexOf("      window.openHealthReport"));
function controls(lang) {
  const fields = {};
  const $ = id => fields[id] ||= {
    style: {}, dataset: { act: (html.match(new RegExp('id="' + id + '"[^>]*data-act="([^"]+)"')) || [])[1] },
    classList: { toggle() {}, contains: name => name === "open" && env.open }, addEventListener(event, fn) { this["on" + event] = fn; },
    focus() {}, scrollIntoView() { env.scrolled = id; },
    setAttribute(key, value) { this[key] = value; }, value: ""
  };
  const actions = [], api = load(lang);
  const u = { iface: "usque0", managed: true, up: true, loc: "FI", colo: "HEL", rules_count: 5 };
  const op = { installed: false, enabled: 0, auto_fallback: 0, region: "EU", running: false };
  const env = { $, document:{documentElement:api.root}, t: api.t, isOpenWrt: false, operaVerified: null, operaChoice: "", transportBusy: "",
    nodeTest: null, lastStatus: { usque: u, opera: op, config: {} },
    lastSelfcheck: null, lastExpertTab: "d2k", activeTab: "expert", check: api.check, SC_ICONS: {}, esc: String,
    window: { confirm() {return true;}, closeSelfcheck() { env.open = false; }, setMode(mode,tab,after) { env.mode=mode; env.lastExpertTab=tab; return after?.(); } },
    poll() {}, toast(message) { env.toastText = message; }, requestError: r => api.t("error", api.message(r.error)), apiPost: async (action, body) => {
      actions.push([action, JSON.parse(JSON.stringify(body))]);
      return env.reply;
    }
  };
  const panel = vm.runInNewContext(transportCode + reportCode +
    "\n({exitAction, renderWarpHealth, renderWarpControls, renderOpera, transportAction, renderSelfcheckResult, renderRecommendation, runRecommendation})", env);
  return { ...panel, $, u, op, env, actions, t: api.t, select: api.select };
}

test("AWG requires a managed tunnel and verified download, and shows actual transport separately from preference", async () => {
  assert.match(html,/id="trBtn-awg"[^>]+data-act="transport_mode" data-v1="awg"[^>]+disabled/);
  for (const lang of languages) {
    const {env, $, u, t, renderWarpControls, renderWarpHealth}=controls(lang);
    const calls=[];
    let accept=false, verified=false;
    env.window.confirm=msg=>{assert.ok(msg.includes("SHA-256") && msg.includes("Cloudflare"));return accept;};
    env.apiPost=async (action,body)=>{
      calls.push([action,body.transport]);
      assert.equal($("trBtn-h3").disabled,true);
      if (action==="warp_cli_install") {
        assert.equal($("awgStatus").textContent,t("exitInstalling"));
        return {ok:true,installed:true,verified};
      }
      assert.equal($("awgStatus").textContent,t("awgStarting"));
      return {ok:true,transport:body.transport};
    };
    const select=()=>env.window.setUsqueTransport("awg");
    u.managed=false;
    renderWarpControls();
    assert.equal($("trBtn-awg").disabled,true);
    await select();
    u.managed=true;
    env.lastStatus.rollback_armed=true;
    renderWarpControls();
    assert.equal($("trBtn-awg").disabled,true);
    await select();
    env.lastStatus.rollback_armed=false;
    env.lastStatus.warp_exit={active:true,installed:true};
    renderWarpControls();
    assert.equal($("trBtn-awg").disabled,true);
    await select();
    env.lastStatus.warp_exit={active:false,installed:false};
    renderWarpControls();
    assert.equal($("trBtn-awg").disabled,false);
    assert.equal($("awgStatus").textContent,t("awgMissing"));
    await select();
    assert.deepEqual(calls,[]);
    accept=true;
    await select();
    assert.deepEqual(calls.splice(0),[["warp_cli_install",undefined]]);
    assert.equal($("awgStatus").textContent,t("apiShaFailed"));
    verified=true;
    await Promise.all([select(),select()]);
    assert.deepEqual(calls.splice(0),[["warp_cli_install",undefined],["set_transport","awg"]]);
    assert.equal(env.toastText,t("awgActive"));
    env.apiPost=async(action,body)=>{calls.push([action,body.transport]);return {ok:false,code:"awg_reverted"};};
    await select();
    assert.deepEqual(calls,[["set_transport","awg"]]);
    assert.equal($("awgStatus").textContent,t("awgReverted"));
    const on=controls(lang);
    on.env.lastStatus.config.usque_transport="awg";
    on.u.transport="h2";
    on.renderWarpControls();
    assert.equal(on.$("awgStatus").textContent,t("awgPending"));
    assert.equal(on.$("trBtn-awg")["aria-pressed"],"true");
    assert.equal(on.$("trBtn-h2").disabled,false);
    on.u.transport="awg";
    on.renderWarpControls();
    assert.equal(on.$("awgStatus").textContent,t("awgActive"));
    assert.equal(on.$("warpProbeCard").hidden,true);
    assert.equal(on.$("warpDonor").hidden,true);
    assert.equal(on.$("warpExitModes").disabled,true);
    renderWarpHealth({...u,transport:"awg",health:"ok"},{mod_youtube_iptv:1},{});
    assert.equal($("flowHeading").textContent,t("awgTunnel"));
    const home=overview(lang);
    const data={active_tunnel:"usque0",usque:{...u,transport:"awg",health:"ok",active_sni:"old.example"}};
    home.env.renderChannel(data,false);
    assert.equal(home.$("channelValue").textContent,"FI · HEL · AWG");
    assert.equal(home.$("channelTitle").textContent,"WARP");
    assert.equal(home.$("channelSni").textContent,"WireGuard · UDP");
    data.usque.up=false;
    home.env.renderChannel(data,false);
    assert.doesNotMatch(home.$("channelValue").textContent,/AWG|FI|HEL/);
  }
});

test("Opera uses the router timestamp in local time only for cached geo routes", () => {
  for (const lang of languages) {
    const {op,renderOpera,$,t}=controls(lang);
    const last=new Date(2026,10,12,9,7,42).getTime()/1000;
    Object.assign(op,{installed:true,enabled:1,running:true,tun_up:true,mode:"transparent",routes_ready:true,
      geo_count:3,geo_routed:3,effective_scope:"geo",geo_dns_last_success:last});
    for (const [stamp,scope,show] of [[last,"geo",true],[null,"geo",false],[last,"all",false],["09:07","geo",false]]) {
      Object.assign(op,{effective_scope:scope,geo_dns_last_success:stamp});
      renderOpera();
      for (const id of ["operaDnsCache","dnsCacheStatus"]) {
        assert.equal($(id).hidden,!show);
        assert.equal($(id).textContent,show?t("geoDnsCached","09:07"):"");
      }
    }
  }
});

test("WARP pills ignore stale up/colo and Opera distinguishes standby, fallback and manual in five languages", () => {
  for (const lang of languages) {
    const { $, t, u, op, renderWarpHealth, renderOpera, renderWarpControls } = controls(lang);
    for (const [health, key, dot] of [["ok", "warpLive", "dot-ok"], ["degraded", "warpFailOpen", "dot-warn"], ["down", "warpDown", "dot-off"]]) {
      Object.assign(u, { health, fail_open: health === "degraded" });
      renderWarpHealth(u, { mod_youtube_iptv: 1 }, {});
      assert.equal($("topTunnel").dataset.health, health);
      assert.equal($("mc-youtube_iptv").dataset.health, health);
      assert.equal($("topDot").className, "dot " + dot);
      assert.equal($("mp-youtube_iptv").textContent, t(key));
      assert.ok($("topTunnelTxt").textContent.includes(health === "ok" ? "FI · HEL" : t(key)));
      assert.equal($("flColoBadge").textContent.includes("FI"), health === "ok");
    }
    renderOpera();
    renderWarpControls();

    assert.equal($("operaInstallButton").hidden, false);
    assert.equal($("operaAuto").disabled, true);
    Object.assign(op, { installed: true, auto_fallback: 1, region: "AM" });
    renderOpera();
    assert.equal($("operaStatus").textContent, t("operaStandby"));
    assert.equal($("operaAuto")["aria-checked"], "true");
    Object.assign(op, { running: true, fallback_active: true, active_region: "AM" });
    renderOpera();
    assert.equal($("operaStatus").textContent, t("operaReserveLive") + " · AM");
    assert.equal($("operaToggle")["aria-checked"],"false");
    assert.equal($("operaToggleLabel").textContent, t("operaManual"));
    Object.assign(op, { enabled: 1, fallback_active: false });
    renderOpera();
    assert.equal($("operaToggle")["aria-checked"],"true");
    assert.equal($("operaToggleLabel").textContent, t("on"));
    u.managed = false;
    renderWarpControls();
    assert.equal($("warpProbe").disabled, true);
    assert.equal($("warpProbeHint").textContent, t("apiFsrManaged"));
  }
});


test("one foreign exit switch, three region buttons, geo and all preserve active scope in all five locales", async () => {
  const card=html.slice(html.indexOf('id="operaCard"'),html.indexOf('id="procSumLbl"'));
  assert.doesNotMatch(card, /on(?:click|change|input)=/i);
  assert.match(card, /id="operaToggle"[^>]*role="switch"/);
  assert.match(html, /data-act="opera_settings"/);
  for (const lang of languages) {
    const { $, u, op, env, actions, t, renderOpera, transportAction }=controls(lang);
    renderOpera();
    assert.ok($("operaToggle").hidden && !$("operaInstallButton").hidden);
    assert.equal($("operaInstallButton").textContent,t("operaInstallButton"));
    Object.assign(op,{installed:true,scope:"geo",geo_count:2});
    await transportAction("opera_region","AM");
    assert.equal($("operaRegionAM")["aria-pressed"],"true");
    await transportAction("opera_scope","all");
    assert.equal($("operaScopeAll")["aria-pressed"],"true");
    assert.equal(actions.length,0);
    const active={...op,enabled:1,active_region:"AM",region:"AM",scope:"all",effective_scope:"all",
      running:true,mode:"transparent",tun_up:true,routes_ready:true,via_warp:true,geo_routed:2};
    env.reply={ok:true,opera:active};
    await transportAction("opera_toggle");
    assert.deepEqual(actions[0],["opera_toggle",{enable:1,region:"AM",scope:"all"}]);
    assert.equal($("operaToggle")["aria-checked"],"true");
    assert.ok($("operaStatus").textContent.includes(t("operaAM")));
    assert.match($("operaStatus").textContent,/WARP/);
    assert.ok($("operaCount").textContent.includes("2"));
    env.reply={ok:true,opera:{...active,effective_scope:"geo",scope:"geo"}};
    await transportAction("opera_scope","geo");
    assert.deepEqual(actions[1],["opera_scope",{scope:"geo"}]);
    assert.equal($("operaScopeGeo")["aria-pressed"],"true");
    env.lastStatus.active_tunnel="usque0";
    renderOpera();
    assert.equal($("operaMode").textContent,t("geoSplit"));
    Object.assign(env.lastStatus.opera,{geo_count:0,geo_routed:0});
    renderOpera();
    assert.equal($("operaMode").textContent,t("geoEmpty"));
    Object.assign(env.lastStatus.opera,{geo_count:2,geo_routed:1});
    renderOpera();
    assert.equal($("operaCount").textContent,t("geoPartial",1,2));
    Object.assign(env.lastStatus.opera,{via_warp:false,effective_scope:"all"});
    u.fail_open=true;
    renderOpera();
    assert.ok($("operaStatus").textContent.includes(t("geoDirect",t("operaAM"))));
    assert.equal($("operaMode").textContent,t("geoFailOpen"));
    assert.equal($("operaScopeGeo")["aria-pressed"],"true");
    env.lastStatus.rollback_armed=true;
    renderOpera();
    await transportAction("opera_region","EU");
    assert.equal(actions.length,2);
    assert.ok($("operaToggle").disabled && $("operaRegionEU").disabled && $("operaScopeAll").disabled);
  }
});

test("transparent manual and automatic Opera use the routed channel in all five languages", () => {
  assert.doesNotMatch(html, /takeover[_-]usque/i);
  for (const lang of languages) {
    const { $, t, u, op, env, renderOpera, renderWarpHealth, renderWarpControls } = controls(lang);
    const state = env.lastStatus;
    const draw = offline => renderWarpHealth(u, { mod_youtube_iptv: 1 }, { custom: 2 }, offline);
    Object.assign(u, { managed: false, health: "degraded", fail_open: true });
    Object.assign(op, { installed: true, running: true, tun_installed: false, mode: "local_proxy",
      tun_up: false, active_region: "EU", fallback_active: true });
    state.active_tunnel = "none";
    renderOpera();
    renderWarpControls();
    assert.equal($("operaAuto").disabled, false);
    assert.equal($("warpProbe").disabled, true);
    assert.equal($("operaMode").textContent, t("operaLocal"));
    assert.match($("operaMode").textContent, /127\.0\.0\.1:18080/);
    assert.equal(draw().viaOpera, false);
    assert.doesNotMatch($("topTunnelTxt").textContent, /Opera/);

    Object.assign(op, { auto_fallback: 1, mode: "transparent", tun_installed: true, tun_up: true,
      tun_iface: "opera0", rules_count: 7 });
    renderOpera();
    assert.equal($("operaMode").textContent, t("operaUnrouted"));
    assert.match($("operaHint").textContent, /TCP/);
    assert.equal(draw().viaOpera, false); // A live TUN alone does not prove a route.
    state.active_tunnel = "opera0";
    renderOpera();
    assert.equal($("operaMode").textContent, t("operaTransparent"));
    assert.equal(draw().viaOpera, true);
    assert.equal($("topTunnelTxt").textContent, t("operaBackupChannel", "EU"));
    assert.equal($("mp-youtube_iptv").textContent, t("operaChannel", "EU"));
    assert.equal($("flRules").textContent, "● " + t("rules", 7));
    assert.equal($("flColoBadge").textContent, "EU");
    assert.equal($("sideFailOpen").hidden, true);
    Object.assign(op, { fallback_active: false, enabled: 1, active_region: "AS" });
    Object.assign(u, { health: "ok", fail_open: false });
    assert.equal(draw().viaOpera, true);
    assert.equal($("topTunnelTxt").textContent, t("operaChannel", "AS"));
    assert.equal($("tg-youtube_iptv")["aria-label"], t("operaChannel", "AS"));
    assert.equal(draw(true).live, false);
    assert.doesNotMatch($("topTunnelTxt").textContent, /Opera/);
    state.active_tunnel = "usque0";
    draw();
    assert.match($("topTunnelTxt").textContent, /FI · HEL/);
    assert.equal($("tunnelHeading").textContent, t("warpTunnel"));
    assert.equal($("flowHeading").textContent, t("masqueTunnel"));
  }
});

test("transport buttons are delegated, apply the measured result and configure Opera", async () => {
  for (const action of ["warp_probe", "warp_apply", "warp_sni_apply", "opera_install", "opera_auto_fallback"]) {
    const button = html.match(new RegExp('<button [^>]*data-act="' + action + '"[^>]*>'));
    assert.ok(button, action);
    assert.doesNotMatch(button[0], /\bonclick=/);
  }

  for (const lang of languages) {
    const p = controls(lang);
    const { $, t, env, u, actions, transportAction } = p;
    const best = { endpoint: "162.159.198.2", port: 4500, transport: "h3", latency_ms: 21 };
    env.reply = { ok: true, best: null };
    await transportAction("warp_probe");
    assert.equal($("warpApply").hidden, true);
    assert.equal($("warpProbeResult").textContent, t("warpNone"));
    env.reply = { ok: true, best };
    await transportAction("warp_probe");
    assert.match($("warpProbeResult").textContent, /162\.159\.198\.2:4500/);
    assert.equal($("warpApply").disabled, false);
    env.reply = { ok: true, armed: true };
    await transportAction("warp_apply");
    assert.deepEqual(actions[2], ["warp_apply", best]);
    assert.equal($("warpApply").hidden, true);
    env.lastStatus.rollback_armed = false;

    env.reply = { ok: true, verified: false, opera: { ...p.op, installed: true } };
    await transportAction("opera_install");
    assert.equal($("operaInstall").textContent, t("operaNoHash"));
    assert.equal($("operaInstallButton").hidden, true);
    await transportAction("opera_region","AS");
    env.reply = { ok: true, armed: true, opera: { ...p.op, installed: true, auto_fallback: 1, region: "AS" } };
    await transportAction("opera_auto_fallback");
    assert.deepEqual(actions[4], ["opera_auto_fallback", { enable: 1, region: "AS", scope: "geo" }]);
  }
});

test("Expert exposes one scrollable top bar and keeps the selected page visible", () => {
  const tabs = html.slice(html.indexOf('<div class="nav-cluster">'), html.indexOf('id="railContent"'));
  assert.ok(tabs.indexOf('id="expertNav"') > tabs.indexOf('id="btnExpert"'));
  assert.deepEqual(Array.from(tabs.matchAll(/data-tab="(\w+)"/g), m => m[1]), ["d2k","groups","smartdns","logs","expert"]);
  assert.equal((html.match(/data-act="expert_tab"/g) || []).length,5);
  assert.doesNotMatch(html,/mobile-dock|mobileDock|dock-btn/);
  assert.match(html, /@media \(max-width:1023px\)[\s\S]*?\.expert-active \.nav-cluster \{[^}]*position: sticky; z-index: 40/);
  assert.match(html, /\.expert-nav \{[^}]*overflow-x: auto/);
  assert.match(html, /safe-area-inset-bottom/);
  assert.match(html, /setAttribute\("aria-current", "page"\)/);
  for (const lang of languages) {
    const {t} = load(lang);
    for (const key of ["navTransport","navLog","customDonor","exitChooseFile","operaRegionsHint","operaKept","dnsOther","dnsOccupied"]) {
      assert.notEqual(t(key),key,lang + " " + key);
    }
  }
});

test("A failed AM/AS trial reports both regions while EU and its transparent path stay selected", async () => {
  for (const lang of languages) {
    const { $, op, env, actions, t, renderOpera, transportAction } = controls(lang);
    Object.assign(op, {installed:true, enabled:1, running:true, active_region:"EU", scope:"geo", effective_scope:"geo",
      mode:"transparent", tun_up:true, routes_ready:true, via_warp:true, geo_count:2, geo_routed:2});
    renderOpera();
    for (const region of ["AM","AS"]) {
      env.reply = {ok:false, code:"region_preserved", opera:{...op,last_region:region,last_reason:"region_unavailable"}};
      await transportAction("opera_region",region);
      assert.deepEqual(actions.at(-1),["opera_region",{region}]);
      assert.equal($("operaStep").textContent,t("operaKept",t("opera"+region),t("operaEU")));
      assert.equal($("operaProgress").dataset.health,"degraded");
      assert.equal($("operaToggle")["aria-checked"],"true");
      assert.equal($("operaRegionEU")["aria-pressed"],"true");
      assert.equal($("operaRegion"+region)["aria-pressed"],"false");
      assert.ok($("operaStatus").textContent.includes(t("operaEU")));
    }
  }
});

test("A private WireGuard file stays local until POST, with no late reads after closing the editor", async () => {
  for (const lang of languages) {
    const { $, env, t, actions, renderWarpControls } = controls(lang);
    env.lastStatus.warp_exit = {mode:"auto",installed:true};
    renderWarpControls();
    $("warpDonor").open = true;
    $("exitMode-wg").onchange();
    const input = $("exitFile"), config = $("exitConfig");
    const file = "[Interface]\r\nAddress = 192.0.2.4\r\n[Peer]";
    let reads = 0;
    for (const size of [16000, 40]) {
      input.files = [{size,text:async()=>{ reads++;return file; }}];
      await input.onchange();
      if (size === 16000) {
        assert.equal($("warpExitStep").textContent,t("exitBadFile"));
        assert.equal(config.value,"");
      } else assert.equal(config.value,file.replace(/\r/g,""));
    }
    assert.equal(reads,1);
    let finish;
    input.files = [{size:40,text:()=>new Promise(resolve => { finish = resolve; })}];
    const pending = input.onchange();
    $("warpDonor").open = false;
    $("warpDonor").ontoggle();
    finish(file);
    await pending;
    assert.equal(config.value,"");
    assert.equal(input.value,"");
    assert.equal(actions.length,0);
    assert.doesNotMatch(JSON.stringify(env.lastStatus),/192\.0\.2\.4/);
  }
});

test("LuCI checks the HTTP panel or the HTTPS service and restarts only FSR in all five languages", async () => {
  const menu = JSON.parse(read("etc/luci/luci-app-fsr.json"));
  assert.deepEqual(menu["admin/services/fsr"], { title: "FSR", action: { type: "view", path: "fsr" } });
  const js = read("etc/luci/fsr.js").replace("__FSR_PORT__", "9087");
  const url = "http://[fd00::1]:9087";
  const labels = new Set(), pending = new Set(), active = new Set();
  const flush = () => new Promise(resolve => setImmediate(resolve));
  for (const lang of languages) {
    for (const protocol of ["http:", "https:"]) {
      let online = false, checked = 0, deny = false, tick;
      const commands = [];
      const rpc = { declare(spec) {
        assert.equal(spec.reject, true);
        return async (...args) => {
          switch (spec.object + "." + spec.method) {
          case "session.access":
            assert.deepEqual(args, ["ubus", "rc", "init"]);
            return !deny;
          case "rc.list":
            assert.deepEqual(Array.from(spec.params), ["name"]);
            assert.equal(protocol, "https:");
            assert.deepEqual(args, ["fsr"]);
            checked++;
            return { fsr: { enabled: true, running: online } };
          case "rc.init":
            assert.deepEqual(Array.from(spec.params), ["name", "action"]);
            commands.push(args);
            if (deny) throw new Error("no access");
            online = true;
            return 0;
          default: assert.fail(spec.method);
          }
        };
      } };
      const context = {
        view: { extend: value => value }, rpc,
        poll: { add: fn => { tick = fn; }, remove: fn => { assert.equal(fn, tick); tick = null; } },
        L: { hasViewPermission: () => true },
        E: (tag, attrs, children) => ({
          tag, attrs, children, style: {}, isConnected: true, textContent: children,
          hasAttribute(k) { return this[k] !== undefined; }, removeAttribute(k) { delete this[k]; }
        }),
        Image: class {
          set src(src) {
            assert.equal(protocol, "http:");
            assert.ok(src.startsWith(url + "/favicon.svg?luci="));
            checked++;
            if (online) this.onload(); else this.onerror();
          }
        },
        setTimeout(fn, ms) { if (ms === 1200) fn(); }, clearTimeout() {},
        window: { location: { hostname: "[fd00::1]", protocol } },
        document: { documentElement: { lang: lang === "fa" ? "" : lang + "-test" } },
        navigator: { language: "fa-IR" }
      };
      const page = vm.runInNewContext("(function(){\n" + js + "\n})()", context);
      for (const key of ["handleSave", "handleSaveApply", "handleReset"]) assert.equal(page[key], null);
      const root = page.render();
      assert.equal(root.attrs.lang, lang);
      assert.equal(root.attrs.dir, ["ar", "fa"].includes(lang) ? "rtl" : "ltr");
      const embed = protocol === "http:";
      const bar = root.children[embed ? 0 : 2], frame = embed && root.children[1];
      const button = bar.children[embed ? 0 : 1], status = bar.children[embed ? 1 : 2];
      const link = bar.children[embed ? 2 : 0];
      assert.match(bar.attrs.style, /flex-wrap:wrap.*gap:/);
      assert.equal(link.tag, "a");
      assert.equal(link.attrs.href, url + "/");
      assert.equal(link.attrs.target, "_blank");
      assert.equal(link.attrs.rel, "noopener noreferrer");
      assert.equal(button.disabled, true);
      await flush();
      assert.ok(checked > 0);
      assert.equal(button.disabled, false);
      const start = button.textContent, down = status.textContent;
      pending.add(start);
      if (embed) {
        labels.add(link.children);
        assert.equal(frame.tag, "iframe");
        assert.equal(frame.src, undefined);
        assert.equal(frame.attrs.referrerpolicy, "no-referrer");
        assert.match(frame.attrs.style, /width: 100%; height: calc\(100vh - 110px\); min-height: 650px; border: none/);
      } else {
        assert.doesNotMatch(JSON.stringify(root.children), /"iframe"/);
        assert.match(root.children[1].children, /HTTPS/);
        assert.equal(link.children[1].children, url);
        assert.equal(link.children[1].attrs.dir, "ltr");
      }
      const job = button.attrs.click();
      assert.equal(button.disabled, true);
      await button.attrs.click();
      await job;
      assert.deepEqual(commands, [["fsr", "restart"]]);
      assert.equal(button.disabled, false);
      active.add(button.textContent);
      assert.notEqual(button.textContent, start);
      assert.notEqual(status.textContent, down);
      if (embed) assert.equal(frame.src, url + "/");
      online = false;
      await tick();
      assert.equal(status.textContent, down);
      if (embed) assert.equal(frame.src, undefined);
      deny = true;
      await button.attrs.click();
      assert.notEqual(status.textContent, down);
      bar.isConnected = false;
      tick();
      assert.equal(tick, null);
      for (const readonly of [false, true]) {
        context.L.hasViewPermission = () => !readonly;
        const another = page.render().children[embed ? 0 : 2].children[embed ? 0 : 1];
        await flush();
        assert.equal(another.disabled, true);
        await another.attrs.click();
        assert.equal(commands.length, 2);
      }
    }
  }
  for (const values of [labels, pending, active]) assert.equal(values.size, 5);
});

test("A foreign DNS socket is labelled external and disables local actions until it is free", () => {
  for (const lang of languages) {
    const {env,fields,config} = overviewDns(lang);
    Object.assign(config,{smartdns_mode:"external",smartdns_port:5354,smartdns_socket:"foreign",mod_smartdns:0});
    env.renderDnsOverview(env.lastStatus);
    assert.equal(fields.dnsForeign.hidden,false);
    assert.equal(fields.dnsForeign.textContent,env.t("dnsOther",5354));
    assert.ok(fields.dnsScope.textContent.includes("5354"));
    for (const id of ["tg-smartdns","sdMode-local","qtProvider","qt-ai"]) assert.equal(fields[id].disabled,true);
    config.smartdns_socket = "free";
    env.renderDnsOverview(env.lastStatus);
    assert.equal(fields.dnsForeign.hidden,true);
    for (const id of ["tg-smartdns","sdMode-local","qtProvider","qt-ai"]) assert.equal(fields[id].disabled,false);
  }
});

test("WARP donor editor separates a confirmed preview from the active exit in five languages", async () => {
  const start = html.indexOf('<details id="warpDonor">');
  assert.ok(start > html.indexOf('id="operaCard"') && html.indexOf('id="operaCard"') > html.indexOf('id="warpProbeCard"'));
  assert.doesNotMatch(html, /VPN Gate|vpngate|warp_countries|exitGate|exitCountry/i);
  const card = html.slice(start, html.indexOf("</details>", start));
  assert.match(card, /<summary data-i18n="customDonor"/);
  assert.match(card, /id="exitFile" type="file"/);
  assert.doesNotMatch(card, /onclick=|onchange=|oninput=/i);
  assert.deepEqual([...card.matchAll(/name="warpExit" value="(\w+)"/g)].map(m=>m[1]), ["auto","wg","socks5"]);
  for (const action of ["warp_cli_install","warp_exit_test","warp_exit_apply","warp_donor_delete"]) {
    assert.ok(card.includes('data-act="' + action + '"'), action);
  }
  for (const lang of languages) {
    const { $, u, t, op, env, actions, exitAction, renderWarpControls, select } = controls(lang);
    const info = env.lastStatus.warp_exit = {mode:"auto", fallback:"usque", installed:false};
    u.warp_cli = false;
    renderWarpControls();
    assert.equal($("warpExitActual").textContent,"FI · HEL");
    assert.equal($("warpCliInstall").hidden,false);
    assert.equal($("warpExitTest").disabled,true);
    assert.match(t("exitSafety"),/60|۶۰|٦٠/);
    env.reply={ok:true, installed:true, verified:true};
    await exitAction("warp_cli_install");
    assert.equal($("warpCliInstall").hidden,true);
    assert.equal($("warpExitStep").textContent,t("exitInstalled"));
    info.mode = "legacy";
    renderWarpControls();
    assert.equal($("warpExitApply").disabled,true);
    assert.equal($("warpExitHint").textContent,t("exitLegacy"));
    await exitAction("warp_exit_apply");
    assert.equal(actions.length,1);
    info.mode = "auto";
    info.socks_saved = true;
    renderWarpControls();
    $("exitMode-socks5").onchange();
    assert.equal($("exitOpera").disabled,true);
    op.auto_fallback=1;
    renderWarpControls();
    $("exitFallback").value="opera";
    $("exitFallback").onchange();
    env.reply={ok:true,loc:"JP",colo:"NRT",warp:"plus"};
    await exitAction("warp_exit_test");
    assert.deepEqual(actions.at(-1),["warp_exit_test",{mode:"socks5",country:"",fallback:"opera"}]);
    assert.equal($("warpExitStep").textContent,t("exitPreview","JP","NRT"));
    assert.equal($("warpExitActual").textContent,"FI · HEL");
    assert.equal(info.mode,"auto");
    select(lang==="en"?"fa":"en");renderWarpControls();
    assert.equal($("exitMode-socks5").checked,true);
    assert.equal($("warpExitStep").textContent,t("exitPreview","JP","NRT"));
    env.reply={ok:false,code:"country_mismatch",error:"untrusted detail"};
    await exitAction("warp_exit_apply");
    assert.equal($("warpExitStep").textContent,t("exitMismatch"));
    assert.equal(info.mode,"auto");
    env.reply={ok:true,armed:true,arm_token:"receipt",loc:"JP",colo:"NRT"};
    await exitAction("warp_exit_apply");
    assert.equal(info.mode,"socks5");
    assert.equal(info.country,"");
    assert.equal($("warpExitStep").textContent,t("exitApplied","JP","NRT"));
    assert.equal($("warpExitApply").disabled,true);
    const n=actions.length;
    await exitAction("warp_exit_apply");
    env.lastStatus.rollback_armed=false;
    info.active=true;renderWarpControls();
    assert.equal($("trBtn-h2").disabled,true);
    assert.equal($("transportHint").textContent,t("exitH3"));
    assert.match($("warpExitHint").textContent,/HTTP\/3/);
    info.active=false;renderWarpControls();
    assert.equal($("trBtn-h2").disabled,false);
    u.managed=false;renderWarpControls();
    assert.equal($("warpExitModes").disabled,true);
    assert.equal($("warpExitTest").disabled,true);
    await exitAction("warp_cli_install");
    assert.equal(actions.length,n);
  }
});

test("WARP donor fields are transient, saved values are never reflected, and failover is localized", async () => {
  const editor=transportCode.slice(transportCode.indexOf("const exitModes"),transportCode.indexOf("function renderWarpControls"));
  assert.doesNotMatch(editor,/localStorage|sessionStorage|console\.|\.error\b/);
  for(const lang of languages) {
    const { $, env, actions, exitAction, renderWarpControls, t }=controls(lang);
    const info=env.lastStatus.warp_exit={mode:"auto",fallback:"usque",installed:true};
    env.lastStatus.active_tunnel="usque0";
    renderWarpControls();
    $("exitMode-wg").onchange();
    assert.equal($("exitWG").hidden,false);
    $("exitConfig").value="[Interface]\nPrivateKey = fake-value\n[Peer]";
    $("exitConfig").oninput();
    renderWarpControls();
    assert.match($("exitConfig").value,/fake-value/);
    env.reply={ok:true,armed:true,arm_token:"receipt",loc:"DE",colo:"FRA"};
    await exitAction("warp_exit_apply");
    assert.equal(info.wg_saved,true);
    assert.equal($("exitConfig").value,"");
    assert.equal($("exitWG").hidden,true);
    assert.equal($("exitSavedText").textContent,t("exitSavedWG"));
    assert.equal($("exitDelete").disabled,true);
    assert.doesNotMatch(JSON.stringify(env.lastStatus),/fake-value|PrivateKey/);
    env.lastStatus.rollback_armed=false;
    $("exitMode-socks5").onchange();
    $("exitAddress").value="192.0.2.41:1080";$("exitUser").value="stub";
    await exitAction("warp_exit_test");
    assert.equal($("warpExitStep").textContent,t("exitBad"));
    $("exitPassword").value="dummy";
    await exitAction("warp_exit_apply");
    assert.equal(info.socks_saved,true);
    for (const id of ["exitUser","exitPassword","exitAddress"]) assert.equal($(id).value,"");
    assert.doesNotMatch(JSON.stringify(env.lastStatus),/dummy|192\.0\.2\.41/);
    env.lastStatus.rollback_armed=false;
    env.reply={ok:true,loc:"DE",colo:"FRA",warp:"on"};
    await exitAction("warp_exit_test");
    assert.deepEqual(actions.at(-1),["warp_exit_test",{mode:"socks5",country:"",fallback:"usque"}]);
    info.reason="migration_failed";info.active=false;
    renderWarpControls();
    assert.ok($("warpExitStep").textContent.includes(t("exitMigrationFailed")));
    assert.ok($("warpExitStep").textContent.includes("usque"));
    env.lastStatus.active_tunnel="opera0";
    renderWarpControls();
    assert.ok($("warpExitStep").textContent.includes("Opera Proxy"));
    info.reason="";
    $("exitMode-wg").onchange();
    assert.equal($("exitDelete").disabled,false);
    env.reply={ok:true};
    await exitAction("warp_donor_delete");
    assert.deepEqual(actions.at(-1),["warp_donor_delete",{mode:"wg"}]);
    assert.equal(info.wg_saved,false);
    assert.equal($("exitWG").hidden,false);
  }
});

test("WARP SNI presets, drafts, validation and observed state in all five languages", async () => {
  const card = html.slice(html.indexOf('id="warpProbeCard"'), html.indexOf('id="operaCard"'));
  assert.match(card, /id="warpSniPreset"/);
  assert.match(card, /id="warpSniCustom"[^>]*dir="ltr"/);
  assert.match(card, /<bdi id="warpSniActive"/);
  assert.match(card, /data-act="warp_sni_apply" disabled/);
  assert.deepEqual([...card.matchAll(/<option value="([^"]*)"/g)].map(m => m[1]),
    ["", "www.google.com", "ya.ru", "vk.com", "custom"]);
  assert.match(html, /"warp_sni_apply"[^\n]*\.includes\(act\)/);
  assert.match(html, /esc\(t\("warpProbeCount"\)\)/);
  for (const lang of languages) {
    const { $, u, actions, t, env, select, renderWarpControls, transportAction } = controls(lang);
    const preset = $("warpSniPreset"), input = $("warpSniCustom"), button = $("warpSniApply");
    const active = $("warpSniActive");
    for (const key of ["warpSni", "warpSniActive", "warpSniDefault", "warpSniCustom", "warpSniDomain",
      "warpSniHint", "warpSniSaved", "apiWarpSni", "warpProbeCount"]) {
      assert.notEqual(t(key), key);
      if (lang !== "en") assert.notEqual(t(key), load("en").t(key));
    }
    assert.match(t("warpProbeHint"), /54|۵۴|٥٤/);
    assert.match(t("warpProbeCount"), /54|۵۴|٥٤/);
    assert.equal(load(lang).message("Enter a valid lowercase domain name"), t("apiWarpSni"));
    u.active_sni = "ya.ru";
    env.lastStatus.config.usque_sni = "";
    renderWarpControls();
    assert.equal(active.textContent, "ya.ru");
    assert.equal(preset.value, "");
    assert.ok(input.hidden && input.disabled && !button.disabled);
    env.lastStatus.config.usque_sni = "saved.example";
    renderWarpControls();
    assert.equal(preset.value, "custom");
    assert.equal(input.value, "saved.example");
    assert.ok(!input.hidden && !input.disabled);
    for (const invalid of ["", " a.com", "a.com\n", ".a.org", "a..b", "a-.b", "a.test/abc",
      "UPPER.example", "127.0.0.1", "a".repeat(64) + ".com", "a.".repeat(126) + "org"]) {
      input.value = invalid;
      input.oninput();
      await transportAction("warp_sni_apply");
      assert.equal(env.toastText, t("apiWarpSni"));
      assert.equal(actions.length, 0);
    }
    input.value = "edge-1.example";
    input.oninput();
    select(lang === "ar" ? "fa" : "ar");
    u.active_sni = "www.google.com";
    renderWarpControls();
    assert.equal(input.value, "edge-1.example");
    assert.equal(active.textContent, "www.google.com");
    select(lang);
    env.reply = { ok: false, error: "Cannot save FSR settings" };
    await transportAction("warp_sni_apply");
    assert.equal(input.value, "edge-1.example");
    assert.equal(env.lastStatus.config.usque_sni, "saved.example");
    assert.equal(active.textContent, "www.google.com");
    env.nodeTest = { best: { endpoint: "162.159.199.1", port: 443, transport: "h2", latency_ms: 9 } };
    env.reply = { ok: true, armed: true };
    const pending = transportAction("warp_sni_apply");
    assert.ok(button.disabled && preset.disabled && input.disabled);
    await transportAction("warp_sni_apply");
    await pending;
    assert.equal(actions.length, 2);
    assert.deepEqual(actions[1], ["set_warp_sni", { sni: "edge-1.example" }]);
    assert.equal(env.nodeTest, null);
    assert.equal(env.toastText, t("warpSniSaved"));
    assert.equal(active.textContent, t("unknown"));
    assert.equal(env.lastStatus.config.usque_sni, "edge-1.example");
    assert.equal(button.disabled, true);
    await transportAction("warp_sni_apply");
    assert.equal(actions.length, 2);
    for (const sni of ["www.google.com", "ya.ru", "vk.com", ""]) {
      env.lastStatus.rollback_armed = false;
      renderWarpControls();
      preset.value = sni;
      preset.onchange();
      assert.ok(input.hidden && input.disabled);
      renderWarpControls();
      assert.equal(preset.value, sni);
      await transportAction("warp_sni_apply");
      assert.deepEqual(actions.at(-1), ["set_warp_sni", { sni }]);
      assert.equal(env.lastStatus.usque_sni, sni);
    }
    env.lastStatus.rollback_armed = false;
    for (const managed of [false, undefined, 1, "true"]) {
      u.managed = managed;
      renderWarpControls();
      assert.ok(preset.disabled && input.disabled && button.disabled);
      await transportAction("warp_sni_apply");
      assert.equal(actions.length, 6);
    }
  }
});

test("Opera shows the current step, localized cause, bounded text and the actual result after retry", async () => {
  assert.match(html, /id="operaCard"[\s\S]*id="operaToggle"[\s\S]*id="operaStep" role="status"[\s\S]*<details id="operaLog"/);
  for (const lang of languages) {
    const { $, t, env, actions, op, renderOpera, transportAction, select } = controls(lang);
    renderOpera();
    assert.equal($("operaProgress").hidden, true);
    let finish;
    env.reply = new Promise(resolve => { finish = resolve; });
    const start = transportAction("opera_install");
    assert.equal($("operaProgress").hidden, false);
    assert.equal($("operaStep").textContent, t("operaDownloading"));
    assert.equal($("operaInstallButton").disabled, true);
    await transportAction("opera_install");
    assert.equal(actions.length, 1);
    const installed = { ...op, installed: true, tun_installed: true };
    finish({ ok: true, opera: installed, verified: true });
    await start;
    assert.equal($("operaStep").textContent, t("operaVerified"));
    assert.equal($("operaLog").hidden, true);
    for (const [reason, key] of Object.entries({
      endpoints_timeout: "operaEndpointsTimeout", region_unavailable: "operaRegionUnavailable",
      port_busy: "operaPortBusy", tun_failed: "operaTunFailed", start_failed: "operaStartFailed"
    })) {
      await transportAction("opera_region","AM");
      env.reply = new Promise(resolve => { finish = resolve; });
      const launch = transportAction("opera_toggle");
      assert.equal($("operaStep").textContent, t("operaStarting", "AM"));
      assert.equal($("operaProgress")["aria-busy"], "true");
      env.lastStatus.opera = { ...installed, log_tail: ["Starting server selection"] };
      renderOpera();
      assert.equal($("operaStep").textContent, t("operaSelecting", "AM"));
      env.lastStatus.opera.log_tail.push("Starting hev-socks5-tunnel");
      renderOpera();
      assert.equal($("operaStep").textContent, t("operaOpeningTunnel", "AM"));
      const log = Array.from({ length: 10 }, (_, i) => i + " <img onerror=alert(1)>");
      const local = reason === "tun_failed";
      finish({ ok: local, code: reason === "port_busy" ? reason : "start_failed",
        opera: { ...installed, running: local, mode: "local_proxy", last_region: "AM", last_reason: reason, log_tail: log } });
      await launch;
      assert.equal($("operaStep").textContent, t(key, "AM", 12));
      assert.equal($("operaProgress").dataset.health, local ? "degraded" : "down");
      assert.equal($("operaLog").hidden, false);
      assert.equal($("operaLogTail").textContent, log.slice(-8).join("\n"));
      assert.equal($("operaLogTail").innerHTML, undefined);
      $("operaLog").open = true;
      renderOpera();
      assert.equal($("operaLog").open, true);
    }
    // Failure in AM, previous working EU process restored. Translation must retain the target.
    Object.assign(env.lastStatus.opera, { active_region: "EU", last_reason: "region_unavailable" });
    select(lang === "ru" ? "ar" : "ru");
    renderOpera();
    assert.equal($("operaStep").textContent, t("operaRegionUnavailable", "AM"));
    select(lang);
    env.reply = { ok: true, opera: { ...installed, enabled: 1, running: true, active_region: "EU",
      mode: "transparent", tun_up: true, last_reason: "", log_tail: [] } };
    await transportAction("opera_toggle");
    assert.equal($("operaStep").textContent, t("operaStarted", "EU"));
    assert.equal($("operaProgress").dataset.health, "ok");
    assert.equal($("operaLog").hidden, true);
    env.reply = { ok: false, code: "busy", error: "Network change pending" };
    await transportAction("opera_toggle");
    assert.equal($("operaStep").textContent, env.requestError(env.reply));
    env.reply = Promise.reject(new Error("offline"));
    await transportAction("opera_toggle");
    assert.equal($("operaStep").textContent, t("connectionError"));
  }
});

test("selfcheck only recommends applicable actions for failed probes or a zero-rule warning", async () => {
  const modal = html.slice(html.indexOf('id="scModal"'), html.indexOf('id="scCopy"'));
  for (const act of ["sc_opera_install", "sc_opera_enable", "sc_warp_probe"]) {
    const button = modal.match(new RegExp('<button [^>]*data-act="' + act + '"[^>]*>'));
    assert.ok(button && !button[0].includes("onclick"), act);
  }
  for (const lang of languages) {
    const { $, env, u, op, actions, renderSelfcheckResult, renderRecommendation, runRecommendation } = controls(lang);
    const show = (id, status, detail = "", rules_count) => {
      env.open = true;
      renderSelfcheckResult({ ok: status !== "fail", checks: [{ id, status, detail, rules_count }] });
      return !$("scRecommendation").hidden;
    };
    for (const id of ["warp", "warp_trace", "youtube"]) {
      assert.equal(show(id, "fail"), true);
      assert.equal(show(id, "warn"), false);
      assert.equal(show(id, "ok"), false);
    }
    assert.equal(show("dns", "fail"), false);
    assert.equal(show("routes", "warn", "10 правил, default=0"), false);
    assert.equal(show("routes", "warn", "0 правил", 10), false);
    assert.equal(show("routes", "fail", "0 правил"), false);
    assert.equal(show("routes", "warn", "0 правил, default=0"), true);
    assert.equal(show("routes", "warn", "", 0), true);
    assert.equal($("scOperaInstall").hidden, false);
    assert.equal($("scOperaEnable").hidden, true);
    assert.equal($("scWarpProbe").hidden, false);
    env.lastStatus.rollback_armed = true;
    renderRecommendation();
    assert.equal($("scOperaInstall").disabled, true);
    await runRecommendation("sc_opera_install");
    assert.equal(actions.length, 0);
    env.lastStatus.rollback_armed = false;
    u.managed = 1;
    renderRecommendation();
    assert.equal($("scWarpProbe").hidden, true);
    await runRecommendation("sc_warp_probe");
    assert.equal(actions.length, 0);
    const ready = { ...op, installed: true, tun_installed: false };
    env.reply = { ok: true, verified: true, opera: ready };
    await runRecommendation("sc_opera_install");
    assert.equal(env.open, false);
    assert.equal(env.mode, "expert");
    assert.equal(env.lastExpertTab, "expert");
    assert.equal(env.scrolled, "operaCard");
    assert.deepEqual(actions, [["opera_install", {}]]);
    show("youtube", "fail");
    assert.equal($("scOperaEnable").hidden, false);
    assert.equal($("scOperaInstall").hidden, true);
    ready.enabled = 1;
    await runRecommendation("sc_opera_enable");
    assert.equal(actions.length, 1);
    Object.assign(ready, { enabled: 0, running: true, fallback_active: true });
    renderRecommendation();
    assert.equal($("scOperaEnable").hidden, true);
    Object.assign(ready, { running: false, fallback_active: false });
    show("warp_trace", "fail");
    env.reply = { ok: true, opera: { ...ready, enabled: 1, running: true, mode: "local_proxy" } };
    await runRecommendation("sc_opera_enable");
    assert.deepEqual(actions[1], ["opera_toggle", { enable: 1, region: "EU", scope: "geo" }]);
    assert.equal($("operaStep").textContent, env.t("operaLocalStarted", "EU"));
    u.managed = true;
    show("warp", "fail");
    env.reply = { ok: true, best: null };
    await runRecommendation("sc_warp_probe");
    assert.equal(env.scrolled, "warpProbeCard");
    assert.deepEqual(actions[2], ["warp_probe", {}]);
    env.lastSelfcheck = null;
    renderRecommendation();
    assert.equal($("scRecommendation").hidden, true);
  }
});

const panelPart = (start, end) => {
  const at = html.indexOf("      " + start);
  assert.notEqual(at, -1, start);
  const until = html.indexOf("      " + end, at + 1);
  assert.ok(until > at, end);
  return html.slice(at, until);
};

test("the service RAM panel follows status in all five languages and counts each process once", () => {
  const section = html.slice(html.indexOf('id="railContent"'), html.indexOf('<section class="router-panel">'));
  assert.match(section, /data-act="check_updates"[\s\S]+id="serviceRam"[\s\S]+data-i18n="serviceRam"/);
  for (const key of ["D2K", "Warp", "Telegram", "Fsr", "Dns", "Opera"]) {
    assert.ok(section.includes('id="ram' + key + '"'));
  }
  assert.match(html, /function render\(data,[\s\S]+?renderServiceRam\(data\);/);
  assert.match(html, /function showDisconnected\(\)[\s\S]+?renderServiceRam\(\{\}\);/);
  const code = panelPart("function processKb", "function renderMetrics");
  const headings = new Set(), via = new Set();
  for (const lang of languages) {
    const { t, root } = load(lang);
    headings.add(t("serviceRam"));
    via.add(t("ramViaWarp"));
    assert.equal(root.dir, ["fa", "ar"].includes(lang) ? "rtl" : "ltr");
    const fields = {};
    const $ = id => fields[id] ||= {
      classList: { toggle(key, on) { this[key] = on; } },
      querySelector(selector) { return $(id + selector); }, style: {}
    };
    const env = { $, t };
    vm.runInNewContext(code, env);
    const amount = key => $("ram" + key + ".ram-amount").textContent;
    const bar = key => $("ram" + key + "i").style.width;
    const rss = {
      d2kd: 1060, d2kc: 1060, usque: 4096, d2ktg: 512, lighttpd: 1024,
      smartdns: 1024, "opera-proxy": 2048, "hev-socks5-tunnel": 1024
    };
    const processes = Object.entries(rss).map(([name, rss_kb]) =>
      ({ name, running: true, rss_kb, rss_mb: +(rss_kb / 1024).toFixed(1) }));
    const data = { processes, config: { tg_backend: "d2ktg", smartdns_mode: "local", smartdns_socket: "owned" },
      usque: { transport: "h3" }, opera: { enabled: 1 } };
    env.renderServiceRam(data);
    assert.equal($("serviceRam").hidden, false);
    assert.equal($("ramTotal").textContent, t("mb", "11.6"));
    assert.equal(amount("D2K"), t("mb", "2.1")); // Round only after adding the two RSS values.
    assert.equal(parseFloat(bar("D2K")), 100 * 2120 / 4096);
    assert.equal($("ramTransport").textContent, "H3");
    assert.equal(bar("Warp"), "100%");
    assert.equal(amount("Telegram"), t("mb", "0.5"));
    assert.equal(bar("Telegram"), "12.5%");
    assert.equal(amount("Fsr"), t("mb", "1.0"));
    assert.equal($("ramDns").hidden, false);
    assert.equal(amount("Dns"), t("mb", "1.0"));
    assert.equal($("ramOpera").hidden, false);
    assert.equal(amount("Opera"), t("mb", "3.0"));
    assert.equal(bar("Opera"), "75%");

    // A stale d2ktg, foreign DNS, and stopped Opera must not inflate the total.
    data.system = { platform: "openwrt" };
    processes.find(p => p.name === "lighttpd").name = "uhttpd";
    for (const p of processes) if (p.name === "opera-proxy" || p.name === "hev-socks5-tunnel") p.running = false;
    data.config = { tg_backend: "usque", smartdns_mode: "external", smartdns_socket: "foreign" };
    data.usque.transport = "awg";
    data.opera.enabled = 0;
    env.renderServiceRam(data);
    assert.equal($("ramTransport").textContent, "AWG");
    assert.equal(amount("Warp"), t("mb", "4.0"));
    assert.equal(amount("Telegram"), t("ramViaWarp"));
    assert.equal($("ramTelegram").classList["ram-shared"], true);
    assert.equal(bar("Telegram"), "0%");
    assert.equal($("ramDns").hidden, true);
    assert.equal($("ramOpera").hidden, true);
    assert.equal($("ramTotal").textContent, t("mb", "7.1"));

    data.usque.transport = "h2";
    data.config.tg_backend = "d2ktg";
    data.processes = [{ name: "usque", running: true, rss_mb: 2.5 }];
    env.renderServiceRam(data);
    assert.equal($("ramTransport").textContent, "H2");
    assert.equal($("ramTelegram").classList["ram-shared"], false);
    assert.equal($("ramTotal").textContent, t("mb", "2.5"));
    data.usque.transport = "";
    data.warp_exit = { active: true };
    env.renderServiceRam(data);
    assert.equal($("ramTransport").textContent, "H3");
    data.processes[0].running = false;
    env.renderServiceRam(data);
    assert.equal($("ramTransport").textContent, "");
    assert.equal(bar("Warp"), "0%");
    assert.equal($("ramTotal").textContent, t("mb", "0.0"));
    env.renderServiceRam({});
    assert.equal($("serviceRam").hidden, true);
  }
  assert.equal(headings.size, 5);
  assert.equal(via.size, 5);
});

test("D2K search preserves original family indexes, matches binding protocols and sorts the live sample", () => {
  const env = {};
  vm.runInNewContext(panelPart("function protocolTag", "function renderD2kOverview"), env);
  const data = {
    families: [
      { suffix: "alpha.io", proto: "QUIC", targets: ["v.alpha.io"] },
      { suffix: "beta.net", proto: "TLS 1.3 + ECH", targets: ["192.0.2.4", "CDN.beta.net"] }
    ],
    boxes: [
      { id: "1", domains: "v.alpha.io", bindings: [
        { target: "v.alpha.io", proto: "QUIC" }, { target: "CDN.beta.net", proto: "TLS 1.3" }] },
      { id: "2", proto: "TLS 1.2", domains: "192.0.2.4" }
    ]
  };
  const pick = (protocol, query) => {
    const {families, boxes} = env.selectD2k(data, protocol, query);
    return [Array.from(families, item => item.index), Array.from(boxes, item => item.id)];
  };
  assert.deepEqual(pick("all", ""), [[0, 1], ["1", "2"]]);
  assert.deepEqual(pick("QUIC", "ALPHA"), [[0], ["1"]]);
  assert.deepEqual(pick("TLS", " cdN. "), [[1], ["1"]]);
  assert.deepEqual(pick("TLS", "192.0"), [[1], ["2"]]);
  assert.deepEqual(pick("QUIC", "beta.net"), [[], []]);
  assert.deepEqual(pick("all", "<svg>"), [[], []]);
  const flows = [
    {target:"z.example", in_kbps:2, bytes_in:6},
    {target:"a.example", in_kbps:2, bytes_in:12},
    {target:"c.test", in_kbps:4, bytes_in:1}
  ];
  const rows = (sort, q="") => Array.from(env.selectFlows(flows, sort, q), f => f.target);
  assert.deepEqual(rows("speed"), ["c.test", "a.example", "z.example"]);
  assert.deepEqual(rows("bytes"), ["a.example", "z.example", "c.test"]);
  assert.deepEqual(rows("name"), ["a.example", "c.test", "z.example"]);
  assert.deepEqual(rows("speed", "EXAMPLE"), ["a.example", "z.example"]);
  assert.equal(flows[0].target, "z.example");
  assert.equal(env.flowDomain("cdn-a.example.org"), true);
  for (const name of ["192.0.2.1", "2001:db8::1", "https://a.net", "a.net:<svg>", "a..net", "a.example\n"]) {
    assert.equal(env.flowDomain(name), false, name);
  }
});

test("theme selection follows system changes only in auto, restores the saved choice and tolerates denied storage", () => {
  for (const initial of ["light", "auto", "dark", "invalid", null]) {
    const store = {fsr_theme: initial};
    const classes = new Set();
    const choices = ["light","auto","dark"].map(v => ({
      dataset:{v1:v}, setAttribute(key,value) { this[key]=String(value); }
    }));
    const media = { matches: true, addEventListener(type, fn) { assert.equal(type,"change"); this.change=fn; } };
    const env = {
      document: { querySelector: () => null, querySelectorAll: () => choices },
      themeData: {},
      window: { matchMedia: query => { assert.match(query, /prefers-color-scheme/); return media; } },
      $: () => ({dataset:env.themeData,classList:{toggle:(key,on) => on ? classes.add(key) : classes.delete(key)}}),
      localStorage: { getItem: k => store[k], setItem: (k,v) => store[k]=v }
    };
    vm.runInNewContext(panelPart("function syncThemeMeta", "function moduleName"), env);
    env.initTheme();
    assert.equal(classes.has("theme-dark"), initial !== "light");
    assert.equal(env.themeData.theme, initial === "light" ? "light" : "dark");
    env.chooseTheme("auto");
    media.matches=false;
    media.change();
    assert.ok(classes.has("theme-light"));
    assert.equal(store.fsr_theme, "auto");
    env.chooseTheme("dark");
    media.change();
    assert.ok(classes.has("theme-dark"));
    assert.equal(store.fsr_theme, "dark");
    env.chooseTheme("light");
    media.matches=true;
    media.change();
    assert.ok(classes.has("theme-light"));
    assert.equal(store.fsr_theme, "light");
    assert.deepEqual(choices.map(b=>b["aria-pressed"]), ["true","false","false"]);
    env.localStorage={getItem(){throw Error("blocked");}, setItem(){throw Error("blocked");}};
    env.initTheme();
    env.chooseTheme("dark");
    assert.ok(classes.has("theme-dark"));
  }
});

test("dashboard controls, WARP capabilities and neutral site diagnoses in five languages", () => {
  for (const action of ["theme", "d2k_protocol", "d2k_search", "open_flows", "close_flows", "flow_sort", "flow_probe"]) {
    const elements = html.match(new RegExp('<[^<>]+data-act="' + action + '"[^<>]*>',"g"));
    assert.ok(elements && elements.length, action);
    for (const el of elements) assert.doesNotMatch(el, /on(click|change|input)=/);
    assert.ok(html.includes('=== "' + action + '"'), action);
  }
  assert.match(html, /id="flowsModal"[^>]+role="dialog"/);
  assert.match(html, /prefers-reduced-motion:\s*reduce[^}]+\.flow-dot/);
  assert.match(html, /\.present === true/);
  assert.doesNotMatch(html, /sTgD\.disabled = isOpenWrt/);
  for (const lang of languages) {
    const {t,message,root} = load(lang);
    assert.equal(root.dir, ["ar","fa"].includes(lang) ? "rtl" : "ltr");
    for (const k of ["themeLight","themeAuto","themeDark","targetSearch","liveFlows","flowSpeed","sortSpeed","sortBytes","sortName","noFlows","noMatches","flowTotals"]) {
      assert.notEqual(t(k), k);
    }
    const env={t};
    vm.runInNewContext(panelPart("function warpUdpHint", "function renderWarpProbeModal"), env);
    assert.equal(env.warpUdpHint({h3:true,h2:true}), "");
    assert.equal(env.warpUdpHint({}), "");
    const hint=env.warpUdpHint({h3:false,h2:true});
    assert.match(hint,/HTTP\/2/);
    assert.match(hint,/netcat/);
    assert.match(hint,/socat/);
    assert.notEqual(env.warpUdpHint({h3:false,h2:false}),hint);
    for (const raw of ["Сайт отказал в доступе (HTTP 403)", "Вероятная гео-блокировка (HTTP 451)",
      "HTTP 403 · 21 мс", "Нет данных D2K", "Доступно обновление через apk",
      "Причина не подтверждена. Возможны авторизация, защита от ботов или гео-ограничение.",
      "Попробуйте выход с зарубежным IP в стране, где сайт доступен."]) {
      if (lang !== "ru") assert.doesNotMatch(message(raw), /[а-яё]/i, raw);
    }
    assert.match(message("Вероятная гео-блокировка (HTTP 451)"),/451/);
  }
});

test("winter follows the local Dec 15–Jan 15 season until explicitly changed", () => {
  const now = (month, day) => new Date(2026, month - 1, day, 12);
  const simulate = (saved, blocked = false) => {
    const storage = {fsr_winter: saved};
    const classes = new Set();
    const toggle = {getAttribute(k) { return this[k]; }, setAttribute(k,v) {this[k]=String(v);}};
    const root = {classList: {toggle(key, value) { if (value) classes.add(key); else classes.delete(key); }}};
    const env = {
      snowGlobe:{sync(){}}, $: id => id === "winterToggle" ? toggle : root,
      localStorage: {
        getItem(key) { if (blocked) throw Error("denied"); return storage[key]; },
        setItem(key,v) { if (blocked) throw Error("denied"); storage[key]=v; }
      }
    };
    vm.runInNewContext(panelPart("function inWinterSeason", "function moduleName"), env);
    const check = on => {
      assert.equal(classes.has("winter"), on);
      assert.equal(toggle["aria-pressed"], String(on));
    };
    return {env, storage, check};
  };
  for (const [m,d,on] of [[12,14,false],[12,15,true],[12,31,true],[1,1,true],[1,15,true],[1,16,false],[7,10,false]]) {
    const {env, storage, check} = simulate();
    env.initWinter(now(m,d));
    check(on);
    assert.equal(storage.fsr_winter, undefined);
    env.toggleWinter();
    check(!on);
    assert.equal(storage.fsr_winter, on ? "off" : "on");
  }
  for (const saved of ["off", "on", "unknown"]) {
    const {env, check} = simulate(saved);
    env.initWinter(now(12,30));
    check(saved !== "off");
    env.applyWinter(now(1,16));
    check(saved === "on");
  }
  const blocked = simulate(null, true);
  blocked.env.initWinter(now(12,15));
  blocked.env.toggleWinter();
  blocked.check(false);
  assert.match(html, /id="winterToggle"[^>]*data-act="toggle_winter"/);
  assert.match(html, /act === "toggle_winter"/);
  assert.match(html, /@media\s*\(prefers-reduced-motion:\s*no-preference\)[^{]*\{[^}]*\.snowfall/);
  assert.match(html, /\.snowfall\s*\{[^}]*pointer-events:\s*none/);
  const flakes = html.match(/class="snowflake"/g) || [];
  assert.ok(flakes.length >= 10 && flakes.length <= 12);
});

test("router curves advance between polls on one clock and honor exact thresholds and motion settings", () => {
  let now=10, frame=null;
  const changes={}, paths={}, motion={matches:false,addEventListener(event,cb){changes[event]=cb;}};
  for (const id of ["cpuSpark","ramSpark","tempSpark"]) {
    const row={dataset:{}};
    paths[id]={row,closest(selector){assert.equal(selector,".meter-row");return row;},
      setAttribute(key,d){assert.equal(key,"d");assert.doesNotMatch(d,/NaN|Infinity/);this.d=d;}};
  }
  const env={window:{matchMedia(q){assert.equal(q,"(prefers-reduced-motion: reduce)");return motion;}},
    $:id=>paths[id],document:{hidden:false,addEventListener(event,cb){changes[event]=cb;}},
    performance:{now:()=>now},
    requestAnimationFrame(cb){assert.equal(frame,null);frame=cb;return 7;},
    cancelAnimationFrame(id){assert.equal(id,7);frame=null;}};
  vm.runInNewContext(panelPart("function statusSample","function processKb"),env);
  const meter=env.createMeterMotion(), history={cpu:[],ram:[],temp:[]};
  const poll=(cpu,ram,temp)=>{
    env.collectSamples(history,{cpu,ram,temp});
    meter.update(history);
    return Object.values(paths).map(p=>p.row.dataset.level);
  };
  const advance=ms=>{
    const callback=frame;frame=null;now+=ms;
    assert.equal(typeof callback,"function");
    callback(now);
  };
  const normal=["normal","normal","normal"], warn=["warn","warn","warn"], hot=["hot","hot","hot"];
  assert.deepEqual(poll(69.99,74.95,67.9),normal);
  assert.equal(frame,null);
  const before=paths.cpuSpark.d;
  now+=2500;
  assert.deepEqual(poll(70,75,68),warn);
  assert.equal(paths.cpuSpark.d,before);
  advance(500);
  const first=paths.cpuSpark.d;
  assert.notEqual(first,before);
  advance(500);
  assert.notEqual(paths.cpuSpark.d,first);
  assert.notEqual(paths.cpuSpark.d,env.sparkPath(history.cpu));
  advance(1500);
  assert.equal(paths.cpuSpark.d,env.sparkPath(history.cpu));
  assert.equal(frame,null);
  assert.deepEqual(poll(84.9,100*225/256,77.9),warn);
  advance(150);
  const inFlight=paths.ramSpark.d;
  assert.deepEqual(poll(85,88,78),hot);
  assert.equal(paths.ramSpark.d,inFlight);
  env.document.hidden=true;changes.visibilitychange();
  assert.equal(frame,null);
  poll(20,65,60);
  assert.equal(frame,null);
  env.document.hidden=false;changes.visibilitychange();
  poll(71,55,45);
  assert.ok(frame);
  motion.matches=true;changes.change();
  assert.equal(frame,null);
  assert.equal(paths.ramSpark.d,env.sparkPath(history.ram));
  assert.deepEqual(poll(12,50,null),["normal","normal",""]);
  assert.equal(paths.tempSpark.d,"");
  poll(12,50,60);
  assert.equal(paths.tempSpark.d.split("M").length,3);
  assert.equal(frame,null);
  for(let i=0;i<23;i++) poll(i,50+i,45+i);
  motion.matches=false;changes.change();
  now+=2500;
  poll(57,84,79);
  const frozen=JSON.stringify(history);
  advance(1200);
  assert.match(paths.cpuSpark.d,/^M-/);
  assert.equal(JSON.stringify(history),frozen);
  advance(1300);
  assert.equal(frame,null);
  assert.equal(paths.cpuSpark.d,env.sparkPath(history.cpu));
  meter.update(history);
  assert.equal(frame,null); // An identical curve needs no animation frame.
  poll(58,85,80);
  assert.ok(frame);
  meter.clear();
  assert.equal(frame,null);
  for (const path of Object.values(paths)) {
    assert.equal(path.d,"");
    assert.equal(path.row.dataset.level,"");
  }
  assert.match(html,/\.meter-row path \{ stroke: var\(--metric, var\(--muted\)\); transition: stroke \.6s/);
  assert.match(html,/\.meter-row bdi \{[^}]*transition: color \.6s/);
  for (const [level,token] of [["normal","trace"],["warn","amber"],["hot","danger"]])
    assert.ok(html.includes('.meter-row[data-level="'+level+'"] { --metric: var(--'+token+'); }'));
});

test("four live metrics keep 20 real polls and handle absent sensors, stale and missing D2K", () => {
  const env = {};
  vm.runInNewContext(panelPart("function statusSample", "function setModCard"), env);
  const data = {
    system: {cpu:{total:0}, mem:{used_mb:48,total_mb:128}, temp_c:47},
    d2k: {present:true,live:true,live_age_sec:1,flows:{in_kbps:412.6}}
  };
  const sample = () => JSON.parse(JSON.stringify(env.statusSample(data)));
  assert.deepEqual(sample(), {cpu:0,ram:37.5,temp:47,rate:412.6});
  const history = {cpu:[], ram:[], temp:[], rate:[]};
  for (let i=0;i<30;i++) {
    data.system.cpu.total=i;
    env.collectSamples(history, sample());
  }
  assert.deepEqual(history.cpu, Array.from({length:20},(_,i)=>i+10));
  assert.equal(history.rate.length,20);
  assert.equal(history.rate[19],412.6);
  data.system = {mem:{used_mb:10,total_mb:0},temp_c:0};
  data.d2k.live_age_sec=60;
  assert.deepEqual(sample(), {cpu:null,ram:null,temp:null,rate:null});
  data.d2k.live_age_sec=0;
  data.d2k.live=false;
  assert.equal(sample().rate,null);
  data.d2k.live=true;
  data.d2k.present=false;
  assert.equal(sample().rate,null);
  data.d2k.present=true;
  data.d2k.flows.in_kbps=0;
  assert.equal(sample().rate,0);
  for (const series of [[], [null], [0], [2,2], [1,2,4,0], [null,2,null,4,5]]) {
    const path = env.sparkPath(series);
    assert.doesNotMatch(path, /NaN|Infinity/);
    if (series.length > 3) assert.match(path, /C/);
  }
  assert.match(panelPart("async function poll()", "function schedulePoll"), /collectSamples\(/);
  assert.doesNotMatch(panelPart("function render(data", "function renderLogsBox"), /collectSamples\(/);
});

test("the paired scene keeps seven search steps and reserves the target table for the dialog", () => {
  assert.match(html, /\.live-panels\s*\{[^}]*grid-template-columns:\s*minmax\(0,\s*1\.05fr\) minmax\(0,\s*1\.15fr\)/);
  const pair = html.slice(html.indexOf('class="live-panels"'), html.indexOf('class="overview-services"'));
  for (const id of ["d2kSearchesBox","flowRate","flowGlobe","flowPill","engineConfirms","engineSamples"]) {
    assert.ok(pair.includes('id="' + id + '"'), id);
  }
  assert.match(pair, /id="flowPill"[^>]+data-act="open_flows"/);
  assert.match(html, /class="step-track"[^>]+role="progressbar"/);
  assert.match(html, /\.step-track\s*\{[^}]*repeat\(7,/);
  const env = {};
  vm.runInNewContext(panelPart("function protocolTag", "function renderD2kOverview"), env);
  const top = Array.from({length:15}, (_,i) => ({target:"host"+i+".test",in_kbps:i,bytes_in:i*2}));
  assert.doesNotMatch(pair, /id="flowPreview"|class="traffic-row"|id="flowSpark"/);
  assert.equal(pair.split('id="flowRate"').length,2);
  assert.match(html, /id="flowsModal"[\s\S]*?id="flowSpark"[\s\S]*?id="flowsList"/);
  assert.deepEqual(Array.from(env.selectFlows(top,"speed",""), r=>r.in_kbps), top.map(r=>r.in_kbps).reverse());
  assert.deepEqual(Array.from(env.selectFlows(top,"speed","host2"), r=>r.target), ["host2.test"]);
  assert.equal(env.flowTone({moving:2,stalled:0}),"");
  assert.equal(env.flowTone({moving:2,stalled:1}),"stalled");
  assert.equal(env.flowTone({error:true}),"error");
  assert.equal(env.searchAge("2026-12-25T10:00:00Z", Date.parse("2026-12-25T10:00:24Z")), "0:24");
  assert.equal(env.searchAge("not a timestamp",0), "");
  for (const language of languages) {
    const {t}=load(language);
    for (const key of ["winterMode","winterQuiet","shakeGlobe","allFlows","liveSelection","panelOverview","staleTelemetry","routerTemp"]) {
      assert.notEqual(t(key),key);
    }
  }
});

test("dashboard channel and reserve reflect WARP, Fail-Open and routed Opera in every locale", () => {
  for (const lang of languages) {
    const {env, t, fields} = overview(lang);
    const usque = {health:"ok", iface:"usque0", colo:"HEL", active_sni:"example.org", transport:"h3"};
    const opera = {installed:true, auto_fallback:1, running:false, region:"EU"};
    const render = active => env.renderChannel({
      usque, opera, config:{mod_youtube_iptv:1},
      active_tunnel:active ? "opera0" : usque.fail_open ? "none" : "usque0"
    }, active);
    render(false);
    assert.equal(fields.channelValue.textContent, "HEL · H3");
    assert.equal(fields.channelSni.textContent, "SNI · example.org");
    assert.equal(fields.reserveStatus.textContent, t("standbyShort") + " · EU");
    usque.active_sni = "consumer-masque.cloudflareclient.com";
    render(false);
    assert.equal(fields.channelSni.textContent, "SNI · " + usque.active_sni);
    assert.equal(fields.channelSni.title, fields.channelSni.textContent);
    assert.ok(fields.warpKpi.title.includes(usque.active_sni));
    Object.assign(usque, {health:"degraded", fail_open:true});
    render(false);
    assert.equal(fields.channelValue.textContent, t("failOpen"));
    assert.equal(fields.warpKpi.dataset.health, "degraded");
    assert.equal(fields.reserveStatus.textContent, t("reserveStopped") + " · EU");
    assert.doesNotMatch(fields.channelSni.textContent, /cloudflareclient/);
    opera.running = true;
    render(false);
    assert.equal(fields.reserveStatus.textContent, t("localProxyShort") + " · EU");
    assert.equal(fields.channelValue.textContent, t("failOpen"));
    Object.assign(opera, {tun_up:true, active_region:"AS"});
    render(false);
    assert.equal(fields.reserveStatus.textContent, t("noOperaRoute") + " · AS");
    render(true);
    assert.equal(fields.channelValue.textContent, "opera0 · AS");
    assert.equal(fields.reserveStatus.dataset.health, "ok");
    assert.equal(fields.dnsReserve.dataset.health, fields.reserveStatus.dataset.health);
    assert.equal(fields.reserveStatus.textContent, t("kpiOperaLive"));
    assert.equal(fields.dnsReserve.textContent, "opera0 · AS");
    assert.equal(fields.channelTitle.textContent, t("operaTitle"));
  }
});

test("dashboard secondary and status text have AA contrast on both sets of surfaces", () => {
  const luminance = hex => {
    const [r,g,b] = hex.match(/../g).map(x => parseInt(x,16) / 255)
      .map(c => c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4);
    return 0.2126 * r + 0.7152 * g + 0.0722 * b;
  };
  for (const selector of ["body", 'body[data-theme="dark"]']) {
    const block = html.split("\n    " + selector + " {")[1].split("}")[0];
    if (selector !== "body") {
      for (const color of ["#07080a","#090a0d","#111316","#15181c","#242830","#f3f4f6","#a1a7b3"])
        assert.ok(block.includes(color), color);
    }
    const colors = Object.fromEntries([...block.matchAll(/--([\w-]+):\s*#([a-f0-9]{6});/gi)]
      .map(([,key,hex]) => [key,luminance(hex)]));
    for (const ink of ["muted","text","ok","warn","danger"]) {
      for (const bg of ["paper","rail","surface","sub-bg","hover"]) {
        const a = colors[ink], b = colors[bg];
        const ratio = (Math.max(a,b) + 0.05) / (Math.min(a,b) + 0.05);
        assert.ok(ratio >= 4.5, selector + " " + ink + " on " + bg + " " + ratio.toFixed(2));
      }
    }
  }
});

test("local panel symbols, delegated actions and reduced motion remain self-contained", () => {
  const artwork = read("www/assets.js");
  const all = html + artwork;
  const ids = [...all.matchAll(/\sid="([\w-]+)"/g)].map(x => x[1]);
  assert.equal(new Set(ids).size, ids.length);
  for (const [,id] of html.matchAll(/<use href="#([\w-]+)"/g)) assert.ok(ids.includes(id), id);
  for (const id of ["quiet-winter","quiet-scan","family-stone","tspu-cell"]) assert.ok(ids.includes(id), id);
  assert.doesNotMatch(artwork, /<script|https?:\/\/|\bon\w+=|\$\{/i);
  const dashboard = html.slice(html.indexOf('<div class="shell">'), html.indexOf('id="tab-d2k"'));
  assert.ok(dashboard.includes('id="winterToggle"'));
  assert.doesNotMatch(dashboard, /\son\w+=/i);
  assert.match(html, /\.winter \.searches-empty \.winter-note\s*\{\s*display:\s*block/);
  assert.match(html, /@media\s*\(prefers-reduced-motion:\s*reduce\)[^@]*animation:\s*none !important/);
  assert.doesNotMatch(html, /@media\s*\(prefers-reduced-motion:\s*reduce\)[^@]*\.winter-note\s*\{\s*display:\s*none/);
  assert.match(html, /\.flow-dot\s*\{\s*display:\s*none/);
  assert.match(html, /:is\(\.stalled, \.error\) \.flow-dot/);
});

test("the six rays use all targets, including overlaps, and stop for zero or stale readings", () => {
  const keys = ["moving","receiving","stalled","idle","no_data","passive"];
  const env = {};
  vm.runInNewContext(panelPart("function streamSignals", "function renderTraffic"), env);
  const mock = () => ({
    classList: {toggle(key, on) { this[key] = on; }},
    style: {setProperty(key, value) { this[key] = Number(value); }}
  });
  const counts = keys.map(count => ({dataset:{count}, parentElement:mock()}));
  const lanes = keys.map(state => ({...mock(),dataset:{state}}));
  const map = {...mock(),querySelectorAll:s => s === "[data-count]" ? counts : s === "[data-state]" ? lanes : []};
  const show = (flows, reason = "") => {
    env.renderStreamMap(map, flows, reason);
    return counts.map(e => String(e.textContent));
  };
  const flows = {moving:31, receiving:8, stalled:7, idle:4, no_data:2, passive:1,
    total:32, top:[{moving:1, stalled:0, flows:3}]};
  assert.deepEqual(show(flows), ["31","8","7","4","2","1"]);
  assert.equal(env.streamSignals(flows, "").total, 32);
  for (let i=0; i<lanes.length; i++) {
    assert.ok(lanes[i].classList.lit && counts[i].parentElement.classList.lit);
    const level = lanes[i].style["--level"];
    assert.ok(level > 0 && level <= 1);
    if (i) assert.ok(level < lanes[i-1].style["--level"]);
  }
  assert.deepEqual(show({...flows,moving:0}), ["0","8","7","4","2","1"]);
  assert.ok(!lanes[0].classList.lit && lanes[1].classList.lit);
  assert.deepEqual(show({total:0,...Object.fromEntries(keys.map(k=>[k,0]))}), keys.map(()=>"0"));
  assert.ok(lanes.every(el => !el.classList.lit));
  assert.deepEqual(show({moving:-1, stalled:7, total:2}), keys.map(()=>"—"));
  assert.deepEqual(show(flows, "stale"), keys.map(()=>"—"));
  assert.ok(lanes.every(el => !el.classList.lit && el.style["--level"]===0));
  assert.deepEqual(show(flows), ["31","8","7","4","2","1"]);
  const scene = html.slice(html.indexOf('class="stream-map"'),html.indexOf('class="overview-services"'));
  for (const key of keys) {
    assert.equal(scene.split('data-state="'+key+'"').length,2,key);
    assert.equal(scene.split('data-count="'+key+'"').length,2,key);
  }
  assert.match(html, /@media\s*\(prefers-reduced-motion:\s*no-preference\)[^@]*\.lane\.lit \.stream-packet/);
  assert.match(html, /\[dir="rtl"\] \.stream-lines\s*\{\s*transform:\s*scaleX\(-1\)/);
  assert.match(html, /animation-duration:[^;]*var\(--level/);
  assert.match(html, /stroke-width:[^;]*var\(--level/);
});


test("waves keep six fixed destinations, split exchanging threads and sleep when invisible", () => {
  const shapes = Array.from({length:6}, (_,i) => Array.from({length:i === 0 ? 3 : 1}, () => {
    const part = () => ({setAttribute(k, v) { this[k] = v; }});
    return {...part(), nextElementSibling:part()};
  }));
  const lanes = shapes.map((rays, i) => ({
    on:false, dataset:{state:["moving","receiving","stalled","idle","no_data","passive"][i]},
    classList:{contains:() => lanes[i].on}, querySelectorAll:() => rays
  }));
  let frame = null, hidden, motion, visible, modal = false, overlayChanged;
  const media = {matches:false, addEventListener:(event, cb) => { motion = cb; }};
  const map = {querySelectorAll:() => lanes, classList:{toggle(){}}};
  const env = {
    document:{hidden:false, addEventListener:(event, cb) => {hidden = cb;},
      querySelector:() => modal, querySelectorAll:() => []},
    window:{matchMedia:() => media}, activeTab:"overview",
    IntersectionObserver: class {constructor(fn) { visible = fn; } observe(){}},
    MutationObserver: class {constructor(fn) { overlayChanged = fn; } observe(){}},
    requestAnimationFrame(fn) { assert.equal(frame,null); frame = fn; return 1; },
    cancelAnimationFrame(id) { assert.equal(id,1); frame = null; }
  };
  vm.runInNewContext(panelPart("function wavePath", "function targetCaption"), env);
  const sync = env.createStreamWaves(map);
  const tick = ms => { const fn = frame; frame = null; fn(ms); };
  const paths = () => shapes.flat().map(r => r.d);
  visible([{isIntersecting:true}]);
  sync();
  assert.equal(frame,null);
  const frozen = paths();
  lanes[0].on = true;
  sync(); sync();
  tick(100); tick(180);
  assert.notEqual(paths()[0], frozen[0]);
  assert.deepEqual(paths().slice(3),frozen.slice(3));
  assert.equal(new Set(paths().slice(0,3)).size,3);
  lanes.forEach(l => { l.on = true; });
  sync(); tick(540);
  for (const [i, rays] of shapes.entries()) {
    const ray = rays[0];
    assert.ok(!/NaN|Infinity/.test(ray.d) && ray.d.endsWith("240 " + (15 + 30*i)));
    assert.notEqual(ray.d, frozen[i === 0 ? 0 : i+2]);
    assert.equal(ray.d,ray.nextElementSibling.d);
  }
  env.document.hidden = true; hidden(); assert.equal(frame,null);
  env.document.hidden = false; hidden(); assert.ok(frame);
  visible([{isIntersecting:false}]); assert.equal(frame,null);
  visible([{isIntersecting:true}]); assert.ok(frame);
  modal = true; overlayChanged(); assert.equal(frame,null);
  modal = false; overlayChanged(); assert.ok(frame);
  media.matches = true; motion(); assert.equal(frame,null);
  media.matches = false; motion(); assert.ok(frame);
  lanes.forEach(l => { l.on = false; }); sync(); assert.equal(frame,null);
  assert.match(html, /\.lane\s*\{[^}]*opacity:\s*0\s*;[^}]*transition:\s*opacity/);
  assert.match(html, /@keyframes stream-fill[^@]*stroke-dashoffset:\s*100/);
  const bundle = html.split('data-state="moving">')[1].split("</g>")[0];
  assert.equal(bundle.split('class="stream-packet"').length - 1,3);
});

test("winter throws from the mitten to each active cell, with a mirrored arc and still idle and completed states", () => {
  const css = html.slice(html.indexOf(".snowman {"),html.indexOf(".phase-name {"));
  assert.match(css,/\.snowman \{ display: none/);
  assert.match(css,/\[dir="rtl"\] \.winter \.snowman \{ transform: scaleX\(-1\)/);
  assert.match(css,/inset-inline-start: -12px;/);
  assert.match(css,/\.winter \.step-track i\.complete \{ background: var\(--trace\)/);
  assert.match(css,/prefers-reduced-motion: no-preference[\s\S]*animation: wind-up [^;]+infinite/);
  assert.match(css,/\.step-track:not\(\[data-step="0"\],\[data-step="6"\]\)::after\s*\{[^}]*--end:[^}]*animation: snow-arc [^;]+infinite/);
  assert.match(css,/@keyframes snow-arc[^@]*inset-inline-start: var\(--end\)/);
  assert.match(css,/i\.current \{ animation: snow-hit [^;]+infinite/);
  for(let step=1;step<=5;step++) assert.ok(html.includes("--target: "+step+".5;"));
  assert.match(css,/prefers-reduced-motion: no-preference[\s\S]*animation: snow-split 1\.8s/);
  assert.equal((css.match(/b:nth-child\([1-5]\)/g) || []).length,5);
  assert.match(css,/@keyframes snow-split[^@]+76%[^@]+translate\(var\(--dx\),var\(--dy\)\)/);
  const bars = Array.from({length:7}, () => ({
    get firstChild(){return !!this.innerHTML;}, set textContent(v){this.innerHTML=v;}
  }));
  const track = {dataset:{set step(n){this.value=String(n);},get step(){return this.value;}},children:bars,setAttribute(k,v){this[k]=v;}};
  const animations = ["wind-up","snow-arc","snow-hit","snow-split","other"].map(animationName=>({animationName}));
  let delay, restarts = 0;
  track.parentElement = {
    style:{setProperty(key,v){ assert.equal(key,"--toss-delay");delay=v; }},
    getAnimations(options) {
      assert.equal(options.subtree,true);
      assert.equal(bars[Number(track.dataset.step)].className,"current");
      restarts++;
      return animations;
    }
  };
  const row = {querySelector:s=>s === ".step-track" ? track : {}};
  const box = {children:[row]};
  const count = {classList:{toggle(name,on){count.active=on;}}};
  const env = {
    document:{documentElement:{lang:"ru"},body:{classList:{contains:k=>k==="winter"}}}, $:id=>id==="d2kSearchesBox"?box:count,
    unavailableReason:()=>"", renderEngine(){}, syncSearchTimer(){}, t:(k,n)=>k==="activeSearches"?n:k, esc:String,
    protocolBadges:()=>"", STEP_NAMES:bars.map((_,i)=>"step"+i), searchSignature:""
  };
  vm.runInNewContext(panelPart("function renderSearches","function showDisconnected"),env);
  for(let step=0;step<7;step++){
    for(const a of animations) a.currentTime=1270;
    env.renderSearches({searches:[{target:"test",step}]});
    assert.match(box.innerHTML,/href="#thrower".*href="#throw-mitten"/);
    assert.equal(track["aria-valuenow"],String(step+1));
    const throwing=step>0 && step<6;
    assert.equal(restarts,Math.min(step,5));
    assert.equal(bars.filter(b=>b.firstChild).length,throwing?1:0);
    if (throwing) {
      assert.equal(delay,"0s");
      assert.equal(bars[step].innerHTML,"<b></b>".repeat(5));
      assert.deepEqual(animations.map(a=>a.currentTime),[0,0,0,0,1270]);
    }
    for(const a of animations) a.currentTime=740;
    assert.equal(count.textContent, step>0 && step<6 ? 1 : 0);
    assert.equal(count.active, step>0 && step<6);
    assert.deepEqual(bars.map(b=>b.className), bars.map((_,i)=>i<step?"complete":i===step?"current":""));
    let writes=0;
    const current=bars[step];
    bars[step]={set className(v){writes++;}};
    env.renderSearches({searches:[{target:"test",step,attempts:5}]});
    assert.equal(writes,0);
    assert.equal(animations[1].currentTime,740);
    assert.equal(restarts,Math.min(step,5));
    bars[step]=current;
  }
  box.children=[row,row,row,row];
  env.renderSearches({searches:[0,2,4,6].map(step=>({target:"sample"+step,step}))});
  assert.equal(count.textContent,2);
  env.renderSearches({searches:[]});
  assert.equal(count.textContent,0);
  assert.equal(count.active,false);
  assert.match(box.innerHTML,/href="#quiet-winter"/);
});


// Run the same queue and renderer as the modal with no network or browser dependencies.
function probeFixture(lang, post, real=false) {
  const el = {};
  const $ = id => el[id] ||= {value:"", innerHTML:"", textContent:"", focus(){}, select(){},
    classList:{add(){this.open=true;},remove(){this.open=false;},contains(){return this.open;}}};
  const {t, message} = load(lang);
  let singles = [];
  const env = {window:{loadPresets(){}}, document:{activeElement:null}, $, t, message, apiPost:post,
    lastStatus:{usque:{up:true},opera:{installed:true}}, transportBusy:"", operaVerified:null, SC_ICONS:{},
    setTimeout, clearTimeout, AbortController, toast(){}, poll(){}, requestError:()=>t("addError"),
    renderSiteProbe:r=>singles.push(r), esc:s=>String(s).replace(/&/g,"&amp;").replace(/</g,"&lt;").replace(/"/g,"&quot;")};
  vm.runInNewContext(panelPart("const STEP_NAMES", "const TITLES") +
    panelPart("const siteServices =", real ? "window.applyProbeWarp =" : "function renderSiteProbe"), env);
  env.window.openProbeModal();
  const run = value => { $("probeDomainInp").value=value; return env.window.runSiteProbe(); };
  return {...env, run, singles, result:()=>$("probeResultBox").innerHTML};
}

function siteSample(domain, overrides={}) {
  const {dns="ok",direct="fail",warp="ok",d2k="skip",code="000",exit="200", ...fields}=overrides;
  return {ok:true,domain,in_warp:false,action:"warp",cdn_domains:["extra.example"],
    checks:[{id:"dns",status:dns},{id:"direct",status:direct,http_code:code},
      {id:"warp",status:warp,http_code:exit},{id:"d2k",status:d2k}],...fields};
}

function viaOpera(domain, options={}, http_code="200", status="ok") {
  const sample=siteSample(domain,{direct:"warn",code:"403",warp:"warn",exit:"451",action:"geoblock",...options});
  sample.checks.push({id:"opera",status,http_code});
  return sample;
}

test("one action requires a measured path and matching API and WAF responses remain neutral",async()=>{
  const domain="api.faceit.com";
  for(const lang of languages) {
    let sample;
    const p=probeFixture(lang, async()=>sample, true);
    for (const code of ["400","401","404","405","403"]) {
      sample=viaOpera(domain,{code,exit:code,action:"warp",possible_geoblock:true},code,"warn");
      const key=code==="403"?"svcWaf":"svcApi";
      const row=p.serviceResult(domain,sample);
      assert.equal(row.verdict,key);
      assert.equal(row.geo,false);
      assert.equal(row.eligible,false);
      await p.run(domain);
      assert.ok(p.result().includes(p.t(key)),lang);
      assert.doesNotMatch(p.result(),/data-act="probe_|sc-ico (fail|warn)/);
    }
    sample=viaOpera(domain,{code:"403",exit:"403",geoblock:true},"403","warn");
    assert.equal(p.serviceResult(domain,sample).verdict,"svcGeo");
    for (const code of ["200","206","301","302"]) {
      sample=viaOpera(domain,{code:"403",exit:"451"},code);
      await p.run(domain);
      assert.equal((p.result().match(/data-act="probe_/g)||[]).length,1);
      assert.match(p.result(),/data-act="probe_geo"/);
      sample=viaOpera(domain,{direct:"fail",code:"000",exit:"000",warp:"fail"},code);
      assert.equal(p.serviceResult(domain,sample).geo,false);
      sample.checks[1].timed_out=sample.checks[2].timed_out=true;
      assert.equal(p.serviceResult(domain,sample).geo,true);
      sample=viaOpera(domain,{direct:"fail",code:"000",warp:"ok",exit:code,action:"warp"});
      await p.run(domain);
      assert.ok(p.result().includes(p.t("addWarp")));
      assert.equal((p.result().match(/data-act="probe_/g)||[]).length,1);
      assert.match(p.result(),/data-act="probe_warp"/);
      assert.match(p.result(),/data-act="d2k_report"/);
      assert.ok(p.result().includes(p.t("reportD2k")));
    }
    for (const r of [
      siteSample(domain,{code:"403",direct:"warn",warp:"warn",exit:"403"}),
      viaOpera(domain,{warp:"skip"}),viaOpera(domain,{direct:"skip"}),
      viaOpera(domain,{exit:"200",warp:"ok"}),viaOpera(domain,{opera_geoblock:true}),
      viaOpera(domain,{code:"200",direct:"ok",geoblock:true}),viaOpera(domain,{},"200","fail"),
      ...["000","204","307","403","451"].map(code=>viaOpera(domain,{},code))
    ]) assert.equal(p.serviceResult(domain,r).geo,false);
  }
});

test("site checks localize 5xx, keep API replies neutral only without country signals and offer a D2K draft on measured failures",async()=>{
  for(const lang of languages) {
    const api=load(lang), domain="test.example";
    let sample;
    const p=probeFixture(lang,async()=>sample,true);
    for(const code of ["500","502","503","504"]) {
      sample=siteSample(domain,{direct:"warn",code,warp:"skip",exit:"000",action:"server_error",
        title:"Сервер вернул ошибку HTTP "+code,recommendation:"Сервис временно недоступен. Повторите проверку позже."});
      await p.run(domain);
      assert.equal(api.message(sample.title),api.t("serverError",code));
      assert.equal(api.message(sample.recommendation),api.t("serverErrorHint"));
      assert.ok(p.result().includes(api.t("serverError",code)));
      assert.ok(p.result().includes(api.t("serverErrorHint")));
      assert.doesNotMatch(p.result(),/probe_warp|d2k_report/);
      assert.equal(p.serviceResult(domain,sample).verdict,"svcServer");
      // A stale cached title must not mask a new failure on an existing route.
      sample=siteSample(domain,{in_warp:true,in_geo:true,direct:"skip",warp:"warn",exit:code,
        action:"in_warp",title:"old success"});
      await p.run(domain);
      assert.ok(p.result().includes(api.t("serverError",code)));
      assert.doesNotMatch(p.result(),/old success|data-act="probe_warp"/);
    }
    for(const code of ["400","405"]) {
      for(const flag of ["geoblock","warp_geoblock","opera_geoblock"]) {
        const r=viaOpera(domain,{code,exit:code,[flag]:true},code,"warn");
        assert.equal(p.serviceResult(domain,r).neutral,false);
      }
    }
    const q=probeFixture(lang,async(a,b)=>siteSample(b.domain),true);
    await q.run("YouTube");
    assert.match(q.result(),/data-act="probe_add_service"/);
    assert.match(q.result(),/data-act="d2k_report"/);
    const ok=probeFixture(lang,async(a,b)=>{
      const code=b.domain.startsWith("youtubei.")?"405":"200";
      return viaOpera(b.domain,{action:"ok",direct:"ok",code,warp:"ok",exit:code},code);
    },true);
    await ok.run("YouTube");
    assert.ok(ok.result().includes(api.t("svcHealthy")));
    assert.doesNotMatch(ok.result(),/class="(fail|warn)"|data-act="d2k_report"/);
  }
});

test("D2K issue drafts isolate one measured domain, allow all cases and reject obsolete responses", async () => {
  assert.match(html,/id="issueSingle" data-act="issue_scope" data-v1="single"/);
  assert.match(html,/id="issueAll" data-act="issue_scope" data-v1="all"/);
  assert.match(html,/openD2kIssueModal\(targets, probe\)/);
  for (const lang of languages) {
    const { $, t } = probeFixture(lang);
    const {message}=load(lang);
    for (const id of ["issueSingle","issueAll"]) {
      $(id).classList.toggle = (name,value) => { $(id)[name] = value; };
      $(id).setAttribute = (name,value) => { $(id)[name] = value; };
    }
    const link=$("d2kIssueGhLink");
    link.removeAttribute = key => { delete link[key]; };
    const domain="test.example";
    const rows=[{domain,reason:"HTTP 451 192.0.2.31 https://test.example/private AA:BB:CC:DD:EE:FF",version:"1.2.3",
      boxes:"нет проблем в коробках D2K"},
      {domain:"other.example",reason:"HTTP 503"},{domain:"sub.test.example",reason:"HTTP 404"}];
    const calls=[];
    const env={window:{},$,t,message,fetch:async url=>{
      const q = new URL(url,"http://fsr").searchParams;
      assert.equal(q.get("format"),"rows");
      calls.push(q.get("domain"));
      // Deliberately include unrelated rows to test both layers of filtering.
      return {json:async()=>({ok:true,model:"Router",arch:"arm64",version:"1.2.3",mode:"apply",
        domain:q.get("domain")||"",rows,log_state:"ok",log_lines:[
          "[d2kc.log] 09:14:13 итог поиска: search=77 target=test.example protocol=quic",
          "[d2kd.log] 09:14:14 QUIC timeout 198.51.100.34 10.2.3.4 172.22.3.1 01-23-45-67-89-AB token=unsafe",
          "[d2kc.log] 09:14:15 tcp16 ```\n# forged cookie: unsafe",
          "[d2kd.log] 09:14:16 test.example pass=0 fail=1 session_id=unsafe",
          "untrusted source"
        ]})};
    }};
    vm.runInNewContext(panelPart("function flowDomain","function protocolBadges")+
      panelPart("let issueRequest","window.copyD2kIssue"),env);
    const probe=siteSample(domain,{code:"403",detail:"https://test.example/private?secret=1"});
    probe.checks.push({id:"opera",status:"warn",timed_out:true,detail:"127.0.0.1"});
    await env.window.openD2kIssueModal([domain,"bad.name\n# forged","127.0.0.1",domain],probe);
    const body=$("d2kIssueText").value;
    assert.deepEqual(calls,[domain]);
    assert.equal($("issueScope").hidden,false);
    assert.equal($("issueSingle")["aria-pressed"],"true");
    assert.ok(body.includes(t("issueSelectedLabel",domain)));
    assert.ok(body.includes(t("timeoutShort")));
    assert.ok(body.includes(t("noBoxesProblem")) && body.includes(t("applying")));
    assert.match(body,/HTTP 403.+HTTP 200[\s\S]+HTTP 451/);
    assert.doesNotMatch(body,/forged|127\.0|192\.0|AA:BB|other\.example|sub\.test|503|404|private|secret/);
    assert.ok(body.includes("### "+t("issueLog")+"\n\n```text\n[d2kc.log]"));
    assert.match(body,/search=77[\s\S]*\[d2kd\.log\] 09:14:14 QUIC timeout/);
    assert.ok(body.includes("test.example pass=0 fail=1 [redacted]"));
    assert.equal(body.split("```").length,3);
    assert.doesNotMatch(body,/198\.51|10\.2|172\.22|01-23|unsafe|untrusted source/);
    assert.equal($("issueLong").hidden,true);
    assert.equal(new URL(link.href).searchParams.get("body"),body);
    await env.showIssueScope("all");
    assert.equal(calls[1],null);
    assert.equal($("issueAll")["aria-pressed"],"true");
    const all=$("d2kIssueText").value;
    assert.ok(all.includes(t("issueAll")));
    assert.match(all,/other\.example/);
    assert.doesNotMatch(all,/HTTP 403/);
    assert.match(all,/\[d2kc\.log\][\s\S]*tcp16/);
    assert.equal(new URL(link.href).searchParams.get("body"),all);
    const normal=env.fetch;
    let finish;
    env.fetch=url=>new Promise(resolve=>{finish=()=>resolve(normal(url));});
    const stale=env.showIssueScope("all");
    assert.equal(link.href,undefined);
    env.fetch=normal;
    await env.showIssueScope("single");
    finish();
    await stale;
    assert.equal($("d2kIssueText").value,body);
    env.fetch=async()=>({json:async()=>({ok:true,domain:"other.example",rows})});
    await env.showIssueScope("single");
    assert.equal($("d2kIssueText").value,t("reportError"));
    assert.equal(link.href,undefined);
    for (const key of ["issueLog","issueLogMissing","issueLogEmpty","issueLogSite","issueLogError","issueLong"]) {
      assert.notEqual(t(key),key,lang+" "+key);
    }
    const excerpt = async (state, lines, scope="single") => {
      env.fetch = async()=>({json:async()=>({ok:true,domain:scope==="single"?domain:"",rows:[],
        log_state:state,log_lines:lines})});
      await env.showIssueScope(scope);
      return $("d2kIssueText").value;
    };
    assert.ok((await excerpt("missing",[])).includes(t("issueLogMissing")));
    assert.ok((await excerpt("empty",[])).includes(t("issueLogSite",domain)));
    assert.ok((await excerpt("empty",[],"all")).includes(t("issueLogEmpty")));
    assert.ok((await excerpt("ok",["[d2kc.log] monkey.example timeout"],"all")).includes("monkey.example timeout"));
    assert.ok((await excerpt("unavailable",[])).includes(t("issueLogError")));
    const long = await excerpt("ok",Array.from({length:35},(_,i)=>"[d2kc.log] "+i+" "+"итог поиска ".repeat(20)));
    assert.equal((long.match(/\[d2kc\.log\]/g)||[]).length,24);
    assert.ok(long.includes("[d2kc.log] 34 "));
    assert.equal($("issueLong").hidden,false);
    assert.equal(new URL(link.href).searchParams.has("body"),false);
    env.fetch=normal;
    await env.window.openD2kIssueModal();
    assert.equal($("issueLong").hidden,true);
    assert.equal($("issueScope").hidden,true);
    assert.equal($("d2kIssueText").value,all);
    env.window.closeD2kIssueModal();
    assert.equal(link.href,undefined);
    assert.equal($("d2kIssueText").value,"");
  }
});

test("Expert confirmation precedes every Autopilot shortcut and only persists a checked acceptance",async()=>{
  assert.match(html,/id="expertWarning"[^>]+role="alertdialog"/);
  assert.match(html,/id="expertStay"[^>]+data-act="expert_cancel"/);
  assert.match(html,/id="operaCount"[^>]+data-act="edit_geo"[^>]+aria-controls="edGeo"/);
  assert.match(html,/id="presetEditor"[\s\S]+?id="edGeo"/);
  for (const lang of languages) {
    const api=load(lang), nodes={}, store={};
    let called=0, focused="", scrolled="", ready;
    const $=id=>nodes[id]||={classList:{add(){this.open=true;},remove(){this.open=false;},toggle(){}},
      focus(){focused=id;},scrollIntoView(){scrolled=id;},setAttribute(){}};
    const window={openTab(id){env.activeTab=id;return ready;}};
    const env={window,$,activeTab:"overview",document:{activeElement:$("btnExpert")},
      localStorage:{getItem:k=>store[k],setItem:(k,v)=>store[k]=v}};
    vm.runInNewContext(panelPart("let lastExpertTab =", "window.openTab =")+
      panelPart("async function openGeoEditor", "window.openSmartdnsSettings ="), env);
    const enter=()=>window.setMode("expert","expert",()=>called++);
    enter();
    assert.equal(focused,"expertStay");
    assert.equal(env.activeTab,"overview");
    assert.equal(called,0);
    $("expertRemember").checked=true;
    env.answerExpert(false);
    assert.deepEqual(store,{});
    assert.equal(called,0);
    assert.equal(focused,"btnExpert");
    enter();
    assert.equal($("expertRemember").checked,false);
    env.answerExpert(true);
    assert.equal(called,1);
    assert.equal(env.activeTab,"expert");
    assert.deepEqual(store,{});
    window.setMode("auto"); enter();
    $("expertRemember").checked=true;
    env.answerExpert(true);
    assert.equal(store.fsr_expert_ack,"1");
    window.setMode("auto"); enter();
    assert.equal(called,3);
    assert.equal($("expertWarning").classList.open,false);
    env.localStorage={getItem(){throw Error("denied");},setItem(){throw Error("denied");}};
    window.setMode("auto"); enter();
    assert.equal(called,3);
    $("expertRemember").checked=true;
    env.answerExpert(true);
    assert.equal(called,4);
    let finish;
    ready = new Promise(resolve=>finish=resolve);
    const link=env.openGeoEditor();
    assert.equal(env.activeTab,"groups");
    assert.notEqual($("presetEditor").open,true);
    finish(); await link;
    assert.equal($("presetEditor").open,true);
    assert.equal(focused,"edGeo");
    assert.equal(scrolled,"edGeo");
    for (const key of ["expertWarningTitle","expertWarningRisk","expertWarningAuto","expertStay","expertEnter","expertRemember","editGeo"]) {
      assert.notEqual(api.t(key),key);
      assert.ok(html.includes('data-i18n="'+key+'"') || html.includes('data-i18n-title="'+key+'"'));
    }
  }
});

test("Autopilot merges long searches and WARP candidates, filters stale and unsafe entries and verifies bulk moves",async()=>{
  assert.match(html,/id="warpRecsOpen"[^>]+data-act="recs_open"/);
  for (const lang of languages) {
    const posts=[], api=load(lang), nodes={}, now=Date.UTC(2026,3,2);
    const $=id=>nodes[id]||={focus(){},classList:{add(){this.open=true;},remove(){this.open=false;},
      toggle(){},contains(){return this.open;}},querySelectorAll(){return [];}};
    const d2k={present:true,live:true,live_age_sec:0,searches:[
      {target:"slow.example",attempts:1,step:2,since:new Date(now-60000).toISOString()},
      {target:"short.example",attempts:4,step:1,since:new Date(now-59000).toISOString()},
      {target:"ready.example",attempts:12,step:6},{target:"hidden.example",attempts:8,warp_excluded:true},
      {target:"five.example",attempts:5,step:3},{target:"<svg>.example",attempts:7},
      {target:"192.0.2.8",attempts:7},{target:"bad..example",attempts:7}
    ]};
    const data={d2k,usque:{up:true},warp_recommendations:[
      {target:"Five.Example",reason:"D2K не подобрал (5 попыток)"},
      {target:"group.example",reason:"Нет рабочего плана D2K (2 обращ.)"}]};
    const env={$,t:api.t,message:api.message,esc:String,document:{documentElement:api.root},Date:{now:()=>now,parse:Date.parse},
      serverOffset:0,disconnected:false,siteSaving:false,updateBusy:false,presetsLoaded:true,lastStatus:data,toast(){},poll(){},
      window:{loadPresets(){},confirm:()=>false,openProbeModal:v=>env.probe=v,runSiteProbe:v=>env.batch=v,
        openD2kIssueModal:v=>env.report=v},
      apiPost:async(act,body)=>{posts.push([act,body]);return {ok:true,added:3,errors:0,skipped:0,warp_routed:true};}};
    vm.runInNewContext(panelPart("const STEP_NAMES", "const TITLES")+
      panelPart("function flowDomain","function protocolBadges")+panelPart("function searchAge","// Counts describe")+
      panelPart("function freshD2k", "function collectSamples")+panelPart("function unavailableReason", "// State counts")+
      panelPart("function serviceSaveMessage","function serviceAdvice")+
      panelPart("function warpSuggestions", "function renderWarpRecs"),env);
    env.openWarpSuggestions();
    assert.equal($("warpRecsOpen").textContent,api.t("warpRecsTitle")+" · 3");
    const rows=$("warpRecsRows").innerHTML;
    assert.match(rows,/slow\.example/);
    assert.match(rows,/1:00/);
    assert.doesNotMatch(rows,/hidden\.|short\.|ready\.|<svg|192\.0|bad\.\.|onclick=/);
    for (const key of ["test","recMove","reportD2k"]) assert.ok(rows.includes(api.t(key)));
    for (const key of ["recCheckAll","recMoveAll","reportD2k"]) assert.ok($("warpRecsActions").innerHTML.includes(api.t(key)));
    await env.suggestionAction("recs_probe","slow.example");
    assert.equal(env.probe,"slow.example");
    env.openWarpSuggestions();
    await env.suggestionAction("recs_probe","");
    assert.deepEqual(Array.from(env.batch),["five.example","group.example","slow.example"]);
    env.openWarpSuggestions();
    await env.suggestionAction("d2k_report","group.example");
    assert.deepEqual(Array.from(env.report),["group.example"]);
    env.openWarpSuggestions();
    await env.suggestionAction("recs_move","");
    assert.equal(posts.length,0);
    data.rollback_armed=true;
    await env.suggestionAction("recs_move","slow.example");
    data.rollback_armed=false;
    data.usque.up=false;
    await env.suggestionAction("recs_move","five.example");
    assert.equal(posts.length,0);
    data.usque.up=true;
    env.window.confirm=()=>true;
    // The fourth search has just crossed a minute but was not shown before the click.
    env.serverOffset=1000;
    await env.suggestionAction("recs_move","");
    assert.equal(posts[0][0],"bulk_add");
    assert.equal(posts[0][1].text,"five.example\ngroup.example\nslow.example");
    assert.equal(posts[0][1].verify_warp,true);
    assert.equal(posts.filter(([a])=>a==="d2k_fallback_record").length,3);
    assert.equal(env.presetsLoaded,false);
    assert.ok($("warpRecsRows").innerHTML.includes("short.example"));
    d2k.live_age_sec=60;
    env.updateWarpSuggestions();
    assert.equal($("warpRecsHint").textContent,api.t("staleTelemetry"));
    assert.equal($("warpRecsRows").innerHTML,"");
    d2k.live_age_sec=1; d2k.searches=[]; data.warp_recommendations=[];
    env.updateWarpSuggestions();
    assert.equal($("warpRecsHint").textContent,api.t("warpRecsEmpty"));
    assert.ok($("warpRecsActions").innerHTML.includes(api.t("recCheckAny")));
    await env.suggestionAction("recs_any");
    assert.equal(env.probe,undefined);
  }
});

test("four UDP games offer the known WARP group once, independently from HTTP health",async()=>{
  for (const lang of languages) {
    const writes=[];
    let routed=false;
    const p=probeFixture(lang,async(a,b)=>{
      if (a==="probe_site") {
        const api=b.domain.includes("api.") || b.domain.includes("account-public");
        const code=api?"401":"200";
        return viaOpera(b.domain,{direct:"ok",warp:"ok",code,exit:code,action:"ok",warp_routed:routed},code);
      }
      assert.equal(a,"bulk_add");
      writes.push(JSON.parse(JSON.stringify(b)));
      return {ok:true,added:3,errors:0,skipped:0,warp_routed:true};
    });
    p.lastStatus.usque.transport="h3";
    for(const q of ["CS2","Roblox","Brawl","Fortnite"]) {
      const s=p.serviceMatches(q)[0];
      routed=false;
      await p.run(q);
      assert.match(p.result(),/UDP.*WARP H3.*Opera.*TCP/);
      assert.ok(p.result().includes(p.t("gameEnable",s.name)),lang);
      assert.equal((p.result().match(/data-act="probe_/g)||[]).length,1);
      if (q==="CS2" || q==="Fortnite") assert.ok(p.result().includes(p.t("svcApi")));
      await Promise.all([p.addServiceDomains(),p.addServiceDomains()]);
      assert.deepEqual(writes.pop(),{list:"custom",group:s.name,text:s.domains.join("\n"),verify_warp:true});
      assert.equal(writes.length,0);
      assert.ok(p.result().includes(p.t("gameActive")));
      routed=true;
      await p.run(q);
      assert.doesNotMatch(p.result(),/data-act="probe_add_service"/);
    }
    routed=false;
    p.lastStatus.usque.transport="h2";
    await p.run("CS2");
    assert.match(p.result(),/data-act="probe_add_service" disabled/);
    await p.addServiceDomains();
    assert.equal(writes.length,0);
  }
});

test("13 built-in service sets are searchable, while ordinary sites keep the single probe", async () => {
  const calls=[];
  const p=probeFixture("en",async(action,body)=>{calls.push([action,body.domain]);return siteSample(body.domain);});
  const all = p.serviceMatches("");
  assert.equal(all.length,13);
  assert.equal(all.filter(s=>s.game).length,7);
  const groups = {
    fortnite:"epicgames.com account-public-service-prod.ol.epicgames.com fortnite-public-service-prod11.ol.epicgames.com cdn1.epicgames.com",
    brawl:"supercell.com store.supercell.com id.supercell.com",
    roblox:"roblox.com apis.roblox.com auth.roblox.com",
    steam:"store.steampowered.com steamcommunity.com api.steampowered.com",
    psn:"playstation.com store.playstation.com auth.api.sonyentertainmentnetwork.com",
    xbox:"xbox.com xboxlive.com login.live.com",
    faceit:"faceit.com api.faceit.com steamcommunity.com",
    youtube:"youtube.com i.ytimg.com youtubei.googleapis.com",
    discord:"discord.com gateway.discord.gg cdn.discordapp.com",
    chatgpt:"chatgpt.com api.openai.com auth.openai.com",
    gemini:"gemini.google.com aistudio.google.com generativelanguage.googleapis.com",
    telegram:"telegram.org web.telegram.org api.telegram.org",
    twitch:"twitch.tv gql.twitch.tv usher.ttvnw.net"
  };
  for(const [q, domains] of Object.entries(groups)){
    assert.equal(p.serviceMatches(q).length,1);
    assert.equal(p.serviceMatches("  "+q.toUpperCase()+" ")[0].domains.join(" "),domains);
  }
  for (const value of ["discord.com","https://store.supercell.com/brawlstars","shop.example.org"]) {
    await p.run(value);
    assert.deepEqual(calls.pop(),["probe_site",value]);
  }
  assert.equal(p.singles.length,3);
  assert.equal(calls.length,0);
  assert.doesNotMatch(html.slice(html.indexOf('id="probeModal"'),html.indexOf('id="fsrDiagModal"')),/\son\w+=/);
});


test("Opera probe and geo action are scoped, deduplicated, localized and bound to the measured domain",async()=>{
  for (const lang of languages) {
    const calls=[];
    const p=probeFixture(lang,async(a,b)=>{
      if(a==="probe_site"){
        if (b.domain==="store.supercell.com") assert.equal(b.path,"/brawlstars");
        else assert.equal(b.path,undefined);
        const bad=b.domain==="store.supercell.com" || b.domain.startsWith("https:");
        const result=siteSample(bad?"store.supercell.com":b.domain,
          {direct:bad?"warn":"ok",code:bad?"403":"200",warp:"warn",exit:"451",action:bad?"denied":"ok",
           geoblock:false,warp_geoblock:true,possible_geoblock:bad});
        result.checks.push({id:"opera",status:"ok",http_code:"200",detail:'<img src=x onerror=alert(1)>'});
        return result;
      }
      calls.push([a,JSON.parse(JSON.stringify(b))]);
      return {ok:true,opera:{installed:true,enabled:1,geo_count:1,geo_routed:1,via_warp:true,
        routes_ready:true,effective_scope:"geo",tun_up:true,active_region:"EU"}};
    },true);
    await p.run("brawl");
    assert.ok(p.result().includes(p.t("geoOpen")),lang);
    assert.match(p.result(),/opera0|Opera/);
    assert.doesNotMatch(p.result(),/<img |extra\.example/);
    assert.equal(calls.length,0);
    await Promise.all([p.applyGeoExit(),p.applyGeoExit()]);
    await p.applyGeoExit();
    assert.deepEqual(calls,[["opera_geo_add",{domains:["store.supercell.com"]}]]);
    assert.ok(p.result().includes(p.t("geoSaved",1)));
    assert.doesNotMatch(p.result(),/data-act="probe_geo"/);
    await p.run("https://store.supercell.com/brawlstars");
    assert.match(p.result(),/data-act="probe_geo"/);
    assert.ok(p.result().includes(p.t("geoOperaCheck")));
    assert.doesNotMatch(p.result(),/data-act="probe_warp"/);
    assert.doesNotMatch(p.result(),/<img /);
    await p.applyGeoExit();
    assert.deepEqual(calls.at(-1),["opera_geo_add",{domains:["store.supercell.com"]}]);
    assert.equal(calls.length,2);
  }
});

test("an active EU route explains the exact change and avoids duplicate routing advice",async()=>{
  for (const lang of languages) {
    let live=false;
    const p=probeFixture(lang,async(a,b)=>{
      const result=siteSample(b.domain,{direct:"warn",code:"403",warp:"warn",exit:"451",in_geo:live,action:"geoblock",recommendation:"GENERIC"});
      result.checks.push({id:"opera",status:"ok",http_code:"200"});
      return result;
    },true);
    Object.assign(p.lastStatus.opera,{active_region:"EU",via_warp:true,routes_ready:true,effective_scope:"geo"});
    await p.run("chatgpt.com");
    assert.ok(p.result().includes(p.t("geoListHint")),lang);
    assert.ok(!p.result().includes(p.t("geoActionHint")));
    assert.doesNotMatch(p.result(),/GENERIC/);
    live=true;
    await p.run("chatgpt.com");
    assert.ok(p.result().includes(p.t("geoAlready")));
    assert.doesNotMatch(p.result(),/GENERIC|data-act="probe_(geo|warp)"/);
  }
});

test("a geo action never reports success for an unconfirmed or wrong path",async()=>{
  const op={tun_up:true,via_warp:true,active_region:"EU",routes_ready:true,effective_scope:"geo",geo_routed:1};
  for (const field of [{via_warp:false},{active_region:"AM"},{routes_ready:false},{effective_scope:"all"},{geo_routed:0},{tun_up:false}]) {
    const p=probeFixture("ru",async(a,b)=>a==="probe_site" ?
      viaOpera(b.domain,{code:"451",geoblock:true}) :
      {ok:true,opera:{...op,...field}},true);
    await p.run("store.supercell.com");
    await p.applyGeoExit();
    assert.doesNotMatch(p.result(),/geo-action ok/);
    assert.match(p.result(),/role="alert"/);
  }
});

test("geo list editor loads separately, preserves other lists, and blocks concurrent writes",async()=>{
  assert.match(html,/id="edGeo" dir="ltr"/);
  assert.match(html,/data-act="save_geo"/);
  for(const lang of languages){
    const {t}=load(lang),inputs={},sent=[],notices=[];
    const $=id=>inputs[id]||={value:""};
    let finish;
    const env={window:{},$,t,transportBusy:"",lastStatus:{rollback_armed:false},
      fetch:async()=>({json:async()=>({ok:true,lists:{custom:"10.0.0.1",exclude_clients:"192.0.2.7",geo_exit:"chatgpt.com"}})}),
      apiPost:(action,body)=>{sent.push([action,JSON.parse(JSON.stringify(body))]);return new Promise(r=>{finish=r;});},
      poll(){},renderPresetLists(){},toast:s=>notices.push(s),requestError:()=>t("apiGeoInput")};
    vm.runInNewContext(panelPart("window.loadPresets = async", '$("probeForm").addEventListener'),env);
    await env.window.loadPresets();
    assert.equal($("edGeo").value,"chatgpt.com");
    $("edGeo").value="";
    env.lastStatus.rollback_armed=true;
    await env.window.savePreset("geo_exit");
    assert.equal(sent.length,0);
    env.lastStatus.rollback_armed=false;
    const first=env.window.savePreset("geo_exit");
    await env.window.savePreset("geo_exit");
    assert.deepEqual(sent,[["presets",{name:"geo_exit",content:""}]]);
    finish({ok:false});await first;
    assert.equal(notices.at(-1),t("apiGeoInput"));
    assert.equal($("saveGeo").disabled,false);
    assert.equal($("edCustom").value,"10.0.0.1");
    assert.equal($("edExclude").value,"192.0.2.7");
  }
});

test("a rejected or absent Opera path never triggers installation, siblings or CDN writes",async()=>{
  const d="store.supercell.com", posts=[];
  let answer;
  const p=probeFixture("en",async(a,b)=>{
    if(a==="probe_site")return answer;
    posts.push([a,Array.from(b.domains)]);
    return {ok:false,error:"route error"};
  },true);
  for (const r of [siteSample(d,{direct:"warn",code:"451",geoblock:true}),
    viaOpera(d,{domain:"other.example"}),viaOpera(d,{in_geo:true}),viaOpera(d,{ok:false}),
    viaOpera(d,{},"403","warn"),viaOpera(d,{},"000","fail")]){
    answer=r;
    await p.run(d);
    assert.doesNotMatch(p.result(),/data-act="probe_geo"/);
    await p.applyGeoExit();
  }
  answer=viaOpera(d);
  p.lastStatus.opera.installed=false;
  await p.run(d);
  await p.applyGeoExit();
  assert.deepEqual(posts,[]);
  p.lastStatus.opera.installed=true;
  await p.run(d);
  await p.applyGeoExit();
  assert.deepEqual(posts,[["opera_geo_add",[d]]]);
  assert.ok(p.result().includes(p.t("addError")));
});

test("Fortnite is sequential, reports partial failures and only writes confirmed catalog domains once", async () => {
  const calls=[], replies=[], writes=[];
  let active=0,peak=0;
  const p=probeFixture("ru",async(action,body)=>{
    if(action==="bulk_add"){
      writes.push(JSON.parse(JSON.stringify(body)));
      return {ok:true,added:2,skipped:1,errors:1};
    }
    assert.equal(action,"probe_site");
    calls.push(body.domain);
    peak=Math.max(peak,++active);
    try { return await new Promise((resolve,reject)=>replies.push({resolve,reject})); }
    finally { active--; }
  });
  const flush=()=>new Promise(r=>setImmediate(r));
  const pending=p.run("Fortnite");
  await flush();
  const domains=Array.from(p.serviceMatches("fortnite")[0].domains);
  assert.deepEqual(calls,[domains[0]]);
  assert.ok(p.$("btnRunProbe").disabled);
  await p.window.runSiteProbe();
  await p.addServiceDomains();
  assert.equal(writes.length,0);
  replies[0].resolve(siteSample(domains[0]));
  await flush();
  assert.ok(p.$("probeProgress").textContent.includes(p.t("svcProgress",1,4)));
  replies[1].reject(new Error("offline"));
  await flush();
  replies[2].resolve(siteSample(domains[2],{direct:"warn",code:"451",geoblock:true}));
  await flush();
  replies[3].resolve(siteSample(domains[3],{in_warp:true}));
  await pending;
  assert.equal(peak,1);
  assert.deepEqual(calls,domains);
  assert.ok(!p.$("btnRunProbe").disabled);
  assert.match(p.result(),/<table/);
  for(const label of [...domains,p.t("svcGeo"),p.t("checkError"),p.t("gameEnable","Fortnite")]) assert.ok(p.result().includes(label),label);
  assert.doesNotMatch(p.result(),/extra\.example/);
  await Promise.all([p.addServiceDomains(),p.addServiceDomains()]);
  await p.addServiceDomains();
  assert.deepEqual(writes,[{list:"custom",group:"Fortnite",verify_warp:true,text:[domains[0],domains[2]].join("\n")}]);
  assert.ok(p.result().includes(p.t("svcSaved",2,1,1)));
});

test("active D2K makes a direct timeout provisional, with retry first and only a verified HTTP 200 WARP alternative", async()=>{
  const domain="example.org";
  const active={d2k_searching:true, d2k_step:4, d2k_phase:"<img onerror=alert(1)>", action:"d2k_searching"};
  for(const lang of languages) {
    let result=siteSample(domain,active);
    result.checks[1].timed_out=true;
    const calls=[];
    const p=probeFixture(lang,async(a,b)=>{calls.push([a,b.domain]);return result;},true);
    await p.run(domain);
    const output=p.result();
    for(const key of ["probeSearching","probeSearchTitle","probeSearchHint","plans","probeRetry","addWarp"]) {
      assert.notEqual(p.t(key),key);
      assert.ok(output.includes(p.t(key)),lang+" "+key);
    }
    assert.equal(load(lang).root.dir,["ar","fa"].includes(lang)?"rtl":"ltr");
    assert.match(output,/class="btn btn-primary" data-act="probe_retry"/);
    assert.match(output,/class="btn" data-act="probe_warp"/);
    assert.ok(output.indexOf("probe_retry") < output.indexOf("probe_warp"));
    assert.doesNotMatch(output,/sc-ico fail|extra\.example|<img|d2k_report|probe_geo/);
    assert.ok(!output.includes(p.t("svcNoReply")));
    result=siteSample(domain,{...active,direct:"ok",code:"200",action:"ok",title:"HTTP 200"});
    await p.window.runSiteProbe();
    assert.deepEqual(calls,[["probe_site",domain],["probe_site",domain]]);
    assert.doesNotMatch(p.result(),/probe_retry|probe_warp/);
    assert.ok(!p.result().includes(p.t("probeSearching")));
    for(const opts of [{exit:"206"},{exit:"302"},{warp:"skip"},{warp:"fail"},{warp_geoblock:true},
      {warp_routed:true},{in_warp:true},{in_geo:true}]) {
      result=siteSample(domain,{...active,...opts});
      await p.run(domain);
      assert.match(p.result(),/probe_retry/);
      assert.doesNotMatch(p.result(),/probe_warp/);
    }
    for(const opts of [{d2k_searching:"true"},{d2k_searching:false},{direct:"skip"},{dns:"fail"},
      {direct:"warn",code:"403"},{direct:"warn",code:"503"}]){
      assert.ok(!p.serviceResult(domain,siteSample(domain,{...active,...opts})).searching);
    }
  }
  assert.equal(load("ru").t("probeRetry"),"Проверить ещё раз");
  assert.match(html,/act === "probe_retry".*window\.runSiteProbe/);
});

test("service and UDP batches wait for D2K per domain and omit pending hosts from bulk changes in all five languages", async()=>{
  for(const lang of languages) {
    let mixed=false;
    const writes=[];
    const p=probeFixture(lang,async(a,b)=>{
      if(a==="probe_site") return siteSample(b.domain,{d2k_searching:!mixed || b.domain.startsWith("store.")});
      writes.push([a,b.text]);
      return {ok:true,added:2,skipped:0,errors:0};
    },true);
    await p.run("Telegram");
    assert.equal(p.result().split("<td class=\"warn\">"+p.t("probeSearchTitle")+"</td>").length-1,3);
    assert.ok(p.result().includes(p.t("probeBatchSearch")));
    assert.ok(!p.result().includes(p.t("svcNoReply")) && !p.result().includes(p.t("svcHealthy")));
    assert.match(p.result(),/probe_retry/);
    assert.doesNotMatch(p.result(),/probe_add_service|via-warp|class="fail"/);
    await p.addServiceDomains();
    assert.deepEqual(writes,[]);
    mixed=true;
    await p.run("brawl");
    assert.ok(p.result().includes(p.t("probeSearchTitle")));
    await p.addServiceDomains();
    assert.deepEqual(writes,[["bulk_add","supercell.com\nid.supercell.com"]]);
  }
});

test("service recommendations distinguish region, DNS, refusals, unknown paths and already routed hosts", () => {
  const p=probeFixture("en"), d="example.org";
  const row=opts=>p.serviceResult(d,siteSample(d,opts));
  assert.equal(row({direct:"warn",code:"403"}).verdict,"svcDenied");
  assert.equal(row({direct:"warn",code:"403",geoblock:true}).verdict,"svcGeo");
  assert.equal(row({warp:"warn",warp_geoblock:true}).verdict,"svcWarpGeo");
  assert.ok(!row({direct:"ok",d2k:"warn",code:"200"}).eligible);
  assert.equal(row({direct:"skip",warp:"fail",exit:"000",action:"in_warp"}).verdict,"svcNoReply");
  assert.equal(p.serviceSaveMessage({ok:true,added:0,skipped:1,errors:0}).tone,"warn");
  assert.equal(p.serviceSaveMessage({ok:true,added:0}).tone,"fail");
  for(const opts of [{ok:false},{domain:"other.org"},{domain:"<img onerror=alert(1)>"},{checks:[]},
    {in_warp:true},{direct:"skip"},{dns:"fail"},{action:"dns"},{warp:"skip",direct:"ok",d2k:"warn"},
    {warp:"fail"},{warp:"warn"},{warp_geoblock:true},{exit:"503"},{direct:"ok",code:"200"}]){
    assert.ok(!row(opts).eligible,JSON.stringify(opts));
  }
});

test("Brawl Stars, non-game probes, failure and cancellation keep five localized modal results isolated",async()=>{
  for(const lang of languages){
    const p=probeFixture(lang,async(a,b)=>a==="probe_site" ? siteSample(b.domain) : {ok:false,error:"<script>"});
    await p.run("brawl");
    assert.equal(p.$("probeDomainInp").value,"Brawl Stars / Supercell");
    for(const k of ["svcDomain","svcDirect","svcVerdict","svcUdp"]){
      assert.notEqual(p.t(k),k);
      assert.ok(p.result().includes(p.t(k)),lang+" "+k);
    }
    await p.addServiceDomains();
    assert.ok(p.result().includes(p.t("addError")));
    await p.run("ChatGPT");
    assert.ok(!p.result().includes(p.t("svcUdp")));
    assert.doesNotMatch(p.result(),/<script>|supercell\.com/);
  }
  let done;
  const calls=[];
  const p=probeFixture("ru",async(_,b)=>{
    calls.push(b.domain);
    if(calls.length===1)await new Promise(resolve=>{done=resolve;});
    return siteSample(b.domain);
  });
  const previous=p.run("discord");
  await new Promise(r=>setImmediate(r));
  p.window.closeProbeModal();
  p.window.openProbeModal();
  const current=p.run("example.org");
  done();
  await Promise.all([previous,current]);
  assert.deepEqual(calls,["discord.com","example.org"]);
  assert.equal(p.singles[0].domain,"example.org");
  assert.doesNotMatch(p.result(),/discord\.com/);
});

test("a gesture shakes the winter miniature without opening a dialog, reduced motion restores the normal control", () => {
  const code=panelPart("function bindGlobe", "const snowGlobe =");
  assert.doesNotMatch(code,/setInterval|setTimeout|requestAnimationFrame|apiPost|fetch\(/);
  for(const lang of languages){
    let now=100, winter=true, runs=0;
    const handlers={}, styles={}, classes=new Set();
    const el={dataset:{},clientWidth:160,clientHeight:170,
      classList:{contains:k=>classes.has(k),remove:k=>classes.delete(k),add(k){classes.add(k);runs++;}},
      style:{setProperty(k,v){styles[k]=v;},removeProperty(k){delete styles[k];}},
      setAttribute(k,v){this[k]=v;},removeAttribute(k){delete this[k];},
      addEventListener(k,f){handlers[k]=f;},setPointerCapture(id){this.captured=id;}
    };
    const {t}=load(lang);
    const media={matches:false,addEventListener(k,f){this[k]=f;}};
    const fields={winterToggle:{getAttribute:()=>String(winter)},flowPill:{disabled:true},globeHint:{dataset:{}}};
    const {sync,shake}=vm.runInNewContext(code+"\nbindGlobe(el)",{
      el, $:id=>fields[id], t, window:{matchMedia:()=>media},performance:{now:()=>now}
    });
    sync();
    assert.equal(el.dataset.act,"shake_globe");
    assert.equal(el.disabled,false);
    assert.equal(el.title,t("shakeGlobe"));
    assert.equal(fields.globeHint.textContent,t("shakeGlobe"));
    assert.equal(el["aria-controls"],undefined);
    handlers.pointerdown({isPrimary:true,button:0,pointerId:9,clientX:22});
    handlers.pointermove({isPrimary:true,offsetX:120,offsetY:170});
    assert.deepEqual(styles,{"--turn":.5,"--lift":1});
    handlers.pointerup({isPrimary:true,clientX:52});
    shake();
    assert.equal(runs,1);
    assert.ok(classes.has("shaken"));
    assert.deepEqual(styles,{});
    now+=500;
    shake();
    assert.equal(runs,2);
    media.matches=true;
    media.change();
    assert.equal(el.disabled,true);
    assert.ok(!classes.has("shaken"));
    fields.flowPill.disabled=false;
    sync();
    assert.equal(el.dataset.act,"open_flows");
    assert.equal(el.title,t("allFlows"));
    assert.equal(el["aria-controls"],"flowsModal");
    now+=500;
    shake();
    handlers.pointermove({isPrimary:true,offsetX:0,offsetY:0});
    assert.deepEqual(styles,{});
    assert.equal(runs,2);
    media.matches=false;
    winter=false;
    sync();
    assert.equal(el.dataset.act,"open_flows");
  }
});

test("normal sphere and winter glass keep separate artwork and preserve the All flows entry", () => {
  const globe = html.match(/<button[^>]+id="flowGlobe"[^>]*>[\s\S]*?<\/button>/)[0];
  for (const label of ['data-act="open_flows"', 'aria-controls="flowsModal"', 'href="#flow-orb"',
    'href="#winter-cottage"', 'href="#globe-tree"', 'href="#winter-bank"', 'href="#winter-plinth"', 'href="#globe-shine"',
    'id="flowRate"', 'id="flowTargets"']) assert.ok(globe.includes(label),label);
  assert.match(html, /\.globe-winter\s*\{\s*display:\s*none/);
  assert.match(html, /\.winter \.globe-winter\s*\{\s*display:\s*inline/);
  assert.match(html, /clip-path="url\(#globe-clip\)"/);
  assert.equal((globe.match(/class="globe-snow /g)||[]).length,3);
  assert.match(html, /@media\s*\(prefers-reduced-motion:\s*no-preference\)[^@]*\.winter \.shaken \.globe-snow \{ animation: settle 4\.65s/);
  assert.match(html, /\.winter \.globe-normal \{ display: none/);
  assert.match(html, /act === "shake_globe"\) snowGlobe\.shake\(\)/);
  assert.match(globe, /clip-path="url\(#snow-border\)"/);
  assert.doesNotMatch(html, /^\s+\.globe-snow\s*\{\s*animation:/m);
  assert.match(html, /act === "open_flows"\) openFlows\(btn\)/);
  let opened = false, focused, rendered;
  const el = {flowsModal:{classList:{add(){opened=true;},remove(){opened=false;},contains(){return opened;}}}};
  for (const id of ["flowGlobe","flowPill","flowsClose"]) el[id]={focus(){ focused=id; }};
  const flows = {total:2, top:[]};
  const env = {$:id=>el[id],lastStatus:{d2k:{flows}}, unavailableReason:()=>"", renderFlows:f=>{rendered=f;}};
  vm.runInNewContext(panelPart("let flowTrigger", "let toastTimer"),env);
  for (const id of ["flowGlobe","flowPill"]) {
    env.openFlows(el[id]);
    assert.ok(opened);
    assert.equal(rendered,flows);
    assert.equal(focused,"flowsClose");
    env.closeFlows();
    assert.equal(focused,id);
    assert.ok(!opened);
  }
  env.unavailableReason=()=>"stale";
  env.openFlows(el.flowGlobe);
  assert.ok(!opened);
});

test("engine counters stay independent of searches, rankings and stale data", () => {
  const env={};
  vm.runInNewContext(panelPart("function engineReadings", "function renderEngine"), env);
  const snap={confirms_count:5,probes_used:12,linked:true,targets_count:21,measurements:{active:3,limit:8},
    families_count:0,boxes_count:2,flows:{total:15},searches:[]};
  const values=(data, reason="")=>({...env.engineReadings(data,reason)});
  assert.deepEqual(values(snap),{confirms:5,probes:12,targets:21,samples:"3/8",engine:true,flows:true,catalog:true});
  const empty={...snap,confirms_count:0,probes_used:0,linked:false,boxes_count:0,targets_count:0,flows:{total:0}};
  assert.deepEqual(values(empty),{confirms:0,probes:0,targets:0,samples:"3/8",engine:false,flows:false,catalog:false});
  assert.deepEqual(values(snap,"stale"),{confirms:"—",probes:"—",targets:"—",samples:"—",engine:false,flows:false,catalog:false});
  assert.equal(values({...snap,linked:"false",probes_used:-7}).engine,false);
  assert.equal(values({...snap,probes_used:-7}).probes,"—");
  assert.equal(values({...snap,boxes_count:0,families_count:1}).catalog,true);
  assert.match(html,/id="d2kSearchesBox"[^>]*><\/div>\s*<[^>]*class="engine-summary"/);
  const search = panelPart("function renderSearches", "function showDisconnected");
  for (const key of ["s.attempts","s.probes","s.family","s.since","renderEngine("]) assert.ok(search.includes(key),key);
});

test("flow states, plural target captions and engine readings in all five languages", () => {
  for (const lang of languages) {
    const {t,root} = load(lang);
    for (const key of ["flowMapHint","flowMoving","flowReceiving","flowStalled","flowIdle","flowNoData","flowPassive",
      "flowShown","flowTargetOne","flowTargetFew","flowTargetMany","engineConfirms","engineProbes","engineTargets",
      "engineSamples","samplesHint","searchAttempts","stageEngine","stageFlows","stageCatalog"]) {
      assert.notEqual(t(key),key);
    }
    const env = {t,document:{documentElement:root}};
    vm.runInNewContext(panelPart("function targetCaption", "function renderTraffic"),env);
    assert.equal(env.targetCaption(null),"—");
    assert.ok(env.targetCaption(15).includes("15"));
    if (lang === "ru") assert.deepEqual([1,2,11,15,21,34].map(env.targetCaption),
      ["1 цель","2 цели","11 целей","15 целей","21 цель","34 цели"]);
    if (lang === "en") assert.deepEqual([1,2].map(env.targetCaption),["1 target","2 targets"]);
  }
});

test("overview keeps DNS outside the D2K gate and links to a single complete Expert catalog", () => {
  const overview = html.match(/<main id="tab-overview"[\s\S]*?<\/main>/)[0];
  const expert = html.match(/<main id="tab-d2k"[\s\S]*?<\/main>/)[0];
  const live = overview.slice(overview.indexOf('class="surface search-panel"'), overview.indexOf('id="d2kSearchesBox"'));
  for (const part of ["d2kVerBadge", "d2kModeBadge", "d2k_check", "d2k_restart", "d2k_clear", "d2k_power", "install_d2k"]) {
    assert.ok(live.includes('"' + part + '"'), part);
  }
  assert.match(overview, /<\/section>\s*<div class="overview-services">\s*<section [^>]*id="dnsOverview"/);
  assert.match(html, /\.overview-services\s*\{[^}]*minmax\(0,\s*1\.85fr\) minmax\(260px,\s*1fr\)/);
  const dns = overview.slice(overview.indexOf('id="dnsOverview"'), overview.indexOf('id="catalogPreview"'));
  for (const action of ["test_ai_providers", "dns_settings", "quick_provider"]) assert.ok(dns.includes('data-act="' + action + '"'));
  for (const field of ["ai_enabled", "doh_enabled", "gaming_enabled"]) {
    assert.ok(dns.includes('data-act="quick_dns" data-v1="' + field + '"'));
  }
  assert.doesNotMatch(dns, /on(click|change)=/);
  assert.match(dns, /id="dnsChart"[^>]*hidden/);
  assert.equal((overview.match(/data-act="open_catalog"/g) || []).length, 2);
  for (const id of ["family-stone", "tspu-cell"]) assert.ok(overview.includes('href="#' + id + '"'));
  for (const id of ["protocolSwitch", "d2kSearch", "d2kRecBadge", "famMedallionsGrid", "scifiCratesGrid"]) {
    const needle = 'id="' + id + '"';
    assert.ok(!overview.includes(needle) && expert.includes(needle), id);
    assert.ok(expert.indexOf(needle) < expert.indexOf("<table"), id);
    assert.equal(html.split(needle).length, 2, id);
  }
  assert.match(html, /act === "open_catalog"\) openOverviewTab\("d2k"\)/);
  assert.match(html, /openSmartdnsSettings = function \(\) \{ openOverviewTab\("smartdns"\)/);
});

test("the rail retains its three module switches and two prominent system buttons without disclosures", () => {
  const rail = html.match(/<aside class="sidebar">[\s\S]*?<\/aside>/)[0];
  assert.doesNotMatch(rail, /<details|quick_dns|quick_provider/);
  assert.equal((rail.match(/data-act="module"/g) || []).length, 3);
  for (const id of ["sideTg-usque", "sideTg-d2ktg", "expertNav", "flCpu", "flRam", "flTemp", "sideModel", "sideUptime"]) {
    assert.ok(rail.includes('id="' + id + '"'), id);
  }
  const buttons = rail.match(/<button[^>]*class="rail-link"[^>]*>[\s\S]*?<\/button>/g);
  assert.equal(buttons.length, 2);
  assert.match(buttons[0], /data-act="fsr_report".*href="#ic-report".*data-i18n="diagnostics"/);
  assert.match(buttons[1], /data-act="check_updates".*href="#ic-update".*data-i18n="panelUpdates"/);
  assert.match(html, /\.rail-link\s*\{[^}]*border:\s*1px solid[^}]*background:\s*var\(--sub-bg\)/);
});

test("small D2K preview ranks activity, counts mixed bindings once per protocol and drops stale readings", () => {
  const fields = {};
  const env = { $: id => fields[id] ||= {}, t:load("en").t, disconnected:false };
  vm.runInNewContext(panelPart("const esc =", "function fmtBytes") +
    panelPart("function shortFamName", "function renderD2kOverview") +
    panelPart("function freshD2k", "function collectSamples") +
    panelPart("function unavailableReason", "function streamSignals"), env);
  const data = {
    present:true, live:true, live_age_sec:0, families_count:5, boxes_count:4,
    families:["quiet", "apple", "cdn", "www.cdn", "<x>"].map((suffix,i) => ({
      suffix, proto:i < 3 ? "QUIC" : "TLS", targets_count:20-i, active:i >= 2
    })),
    boxes:[
      {id:"T1", targets:25, proto:"TLS"},
      {id:"T2", targets:6, active:true, proto:"QUIC"},
      {id:"T3", targets:9, bindings:[{target:"a",proto:"QUIC"},{target:"b",proto:"QUIC"},{target:"c",proto:"TLS"}]},
      {id:"T4", targets:2, proto:"TCP"}
    ], flows:{top:[{target:"a",moving:1}]}
  };
  const saved = JSON.stringify(data);
  env.renderCatalogPreview(data);
  assert.equal(fields.previewFamilies.textContent,5);
  assert.equal(fields.previewBoxes.textContent,4);
  assert.equal(fields.familyProtocols.textContent,"QUIC 3 · TLS 2");
  assert.equal(fields.boxProtocols.textContent,"QUIC 2 · TLS 2");
  assert.deepEqual(Array.from(env.catalogPreview(data).chips, r => r.name), ["cdn","<x>","T3","T2"]);
  assert.equal(JSON.stringify(data),saved);
  assert.match(fields.catalogChips.innerHTML, /&lt;x&gt;/);
  assert.doesNotMatch(fields.catalogChips.innerHTML, /<x>|quiet/);
  env.renderCatalogPreview({...data,live_age_sec:60});
  assert.equal(fields.previewBoxes.textContent,"—");
  assert.equal(fields.familyProtocols.textContent,"—");
  assert.equal(fields.catalogChips.textContent,env.t("staleTelemetry"));
  env.renderCatalogPreview({present:false});
  assert.equal(fields.catalogChips.textContent,env.t("noD2k"));
});

function overviewDns(lang) {
  const fields = {}, requests = [];
  const config = { smartdns_mode:"external", external_dns_ip:"192.0.2.2", smartdns_ai_provider:"comss",
    smartdns_ai_enabled:1, smartdns_doh_enabled:0, smartdns_gaming_enabled:1 };
  const env = {
    window:{}, ...load(lang), disconnected:false, quickDnsBusy:false, updateBusy:false,
    lastStatus:{config}, lastSelfcheck:null, lastProviders:null, testingProviders:false, sdnsFormInit:true,
    $: id => fields[id] ||= {
      classList:{toggle(){},remove(){}}, dataset:{}, setAttribute(k,v){this[k]=v;}, querySelector(){return this;}
    },
    toast(){}, stateLabel:String, requestError:r => r.error, poll:async()=>{},
    apiPost(action, payload){ requests.push([action,payload]); return env.reply; }
  };
  env.document = {documentElement:env.root};
  const list = html.match(/<select [^>]*id="qtProvider"[\s\S]*?<\/select>/)[0];
  env.$("qtProvider").options = Array.from(list.matchAll(/value="([^"]+)" data-host="([^"]+)">([^<]+)</g),
    ([,value,host,textContent]) => ({value,dataset:{host},textContent}));
  vm.runInNewContext(panelPart("const esc =", "function fmtBytes") +
    panelPart("async function saveQuickDns", "window.selectSdnsMode") +
    panelPart("function renderDnsCheck", "window.pickBestAiProvider"), env);
  return {env, fields, requests, config};
}

test("LAN DNS reflects confirmed local interception, including RTL, disconnection and Fail-Open", () => {
  for (const lang of languages) {
    const {env,fields,config,requests} = overviewDns(lang);
    const draw = () => env.renderDnsOverview(env.lastStatus);
    const route = ["ar","fa"].includes(lang) ? "\u206653 → 5454\u2069" : "53 → 5454";
    for (const key of ["dnsLanOn","dnsLanOff","dnsLanHint","localDesc"]) assert.notEqual(env.t(key),key);
    assert.ok(env.t("dnsLanHint").includes("DoH"));
    assert.equal((html.match(/data-i18n="dnsLanHint"/g)||[]).length,2);
    draw();
    assert.ok(fields.dnsLanStatus.hidden && fields.dnsLanHint.hidden && fields.dnsLanExpert.hidden);
    Object.assign(config,{smartdns_mode:"local",mod_smartdns:1,smartdns_port:5454,smartdns_socket:"owned"});
    for (const active of [undefined,false,"true",true,false]) {
      config.smartdns_lan_active = active;
      draw();
      assert.equal(fields.dnsLanStatus.hidden,false);
      assert.equal(fields.dnsLanHint.hidden,false);
      assert.equal(fields.dnsLanExpert.hidden,false);
      assert.equal(fields.dnsLanStatus.textContent,env.t(active===true ? "dnsLanOn" : "dnsLanOff",route));
      assert.equal(fields.dnsLanExpertStatus.textContent,fields.dnsLanStatus.textContent);
      assert.equal(fields.dnsLanStatus.dataset.active,String(active===true));
    }
    config.smartdns_lan_active = true;
    config.smartdns_socket = "free";
    draw();
    assert.equal(fields.dnsLanStatus.textContent,env.t("dnsLanOff",route));
    config.smartdns_socket = "owned";
    for (const mode of ["external","system","standby","local"]) {
      config.smartdns_mode = mode;
      env.disconnected = mode === "local";
      draw();
      assert.ok(fields.dnsLanStatus.hidden && fields.dnsLanExpert.hidden && fields.dnsLanHint.hidden);
      assert.equal(fields.dnsLanStatus.textContent,"");
    }
    assert.equal(requests.length,0);
  }
});

test("DNS mode, previous check and selected upstream are independent in all five languages", () => {
  for (const lang of languages) {
    const {env, fields, requests, config} = overviewDns(lang);
    const draw = () => env.renderDnsOverview(env.lastStatus);
    const t = env.t;
    for (const key of ["smartDnsAi","catalogTitle","openInExpert","testProviders","dnsTestHint","defaultAiRoute",
      "savedDoh","dnsWarning","dnsFailed","dnsPassed","selectedAi","fastestAi","dnsAiSelected","localDnsOff","dnsUnchecked"]) {
      assert.notEqual(t(key), key, lang + " " + key);
    }
    draw();
    const ltr = value => ["ar","fa"].includes(lang) ? "\u2066" + value + "\u2069" : value;
    assert.equal(fields.dnsActiveMode.textContent,t("externalDns") + " · " + ltr("192.0.2.2"));
    assert.equal(fields.dnsUpstream.textContent,"dns.comss.one");
    assert.equal(fields.dnsUpstreamLabel.textContent,t("savedDoh"));
    assert.equal(fields.dnsCheck.textContent,t("dnsUnchecked"));
    assert.equal(fields["qt-ai"]["aria-checked"],"true");
    assert.equal(fields["qt-doh"]["aria-checked"],"false");
    assert.equal(fields["qt-gaming"]["aria-checked"],"true");
    Object.assign(config,{smartdns_mode:"local",mod_smartdns:1,smartdns_port:5354,smartdns_ai_provider:"dns-ai"});
    for (const [status,health] of [["ok","ok"],["fail","down"],["warn","degraded"],["skip",""]]) {
      env.lastStatus.last_selfcheck = {ts:"12:34:56",checks:[{id:"warp",status:"fail"},{id:"dns",status}]};
      draw();
      assert.equal(fields.dnsCheck.dataset.health,health);
      assert.equal(fields.dnsCheck.textContent.includes(ltr("12:34:56")),!!health);
    }
    assert.equal(fields.dnsActiveMode.textContent,t("localSmartDns") + " " + ltr(":5354"));
    assert.equal(fields.dnsUpstream.textContent,"dns.dns-ai.ru");
    assert.equal(fields.dnsUpstreamLabel.textContent,t("aiDoh"));
    config.mod_smartdns=0;
    draw();
    assert.equal(fields.dnsActiveMode.textContent,t("localDnsOff"));
    config.smartdns_mode="system";
    draw();
    assert.equal(fields.dnsActiveMode.textContent,t("systemDns"));
    env.disconnected=true;
    draw();
    assert.equal(fields.dnsCheck.dataset.health,"");
    assert.equal(fields.dnsUpstream.textContent,"—");
    assert.equal(fields.qtProvider.disabled,true);
    assert.equal(requests.length,0);
  }
});

test("the same explicit test fills both DNS views, ignores invalid timings and never changes the provider", async () => {
  const {env, fields, requests, config} = overviewDns("en");
  const ids = fields.qtProvider.options.map(o => o.value);
  assert.deepEqual(ids,["comss","dns-ai","geohide-eu","astracat","magicdns","dagami"]);
  env.renderDnsOverview(env.lastStatus);
  let finish;
  env.reply = new Promise(resolve => {finish = resolve;});
  const run = env.window.testAiProviders();
  await env.window.testAiProviders();
  assert.equal(requests.length,1);
  assert.ok(fields.testOverviewProviders.disabled && fields.btnTestAiProv.disabled && fields.dnsChart.hidden);
  finish({ok:true, best:"geo", providers:[
    {id:"comss",name:"<img>",ok:true,ms:50,code:"200"},
    {id:"dns-ai",ok:false,ms:0,code:"503"},
    {id:"geohide-eu",ok:true,ms:20,code:"200"},
    {id:"astracat",ok:true,ms:-10},
    {id:"magicdns",ok:true,ms:null},
    {id:"dagami",ok:true,ms:Infinity},
    {id:"<script>",ok:true,ms:0}
  ]});
  await run;
  const chart = fields.dnsChart.innerHTML;
  assert.equal((chart.match(/class="dns-sample/g) || []).length,6);
  assert.equal((chart.match(/scaleX\(/g) || []).length,2);
  assert.match(chart,/fastest[^>]*GeoHide EU/);
  assert.match(chart,/selected[^>]*Comss.one/);
  assert.match(chart,/HTTP 503/);
  assert.doesNotMatch(chart,/<img>|<script>|Infinity|NaN/);
  assert.match(fields.aiProvTestBox.innerHTML,/GeoHide EU/);
  assert.ok(!fields.btnTestAiProv.disabled && !fields.testOverviewProviders.disabled && !fields.dnsChart.hidden);
  config.smartdns_ai_provider = "dns-ai";
  env.renderDnsOverview(env.lastStatus);
  assert.match(fields.dnsChart.innerHTML,/selected[^>]*DNS-AI/);
  assert.deepEqual(requests.map(([a])=>a), ["test_ai_providers"]);
  env.reply = {ok:true,providers:ids.map(id=>({id,ok:false,code:"000",ms:0}))};
  await env.window.testAiProviders();
  assert.doesNotMatch(fields.dnsChart.innerHTML,/fastest|scaleX\(|0 ms/);
  env.reply = {ok:false,providers:[]};
  await env.window.testAiProviders();
  assert.ok(fields.dnsChart.hidden && !fields.dnsSummary.hidden);
  assert.equal(fields.dnsTestHint.textContent,env.t("providerError"));
});

test("overview toggles post one DNS setting at a time and keep the saved choice on failure", async () => {
  const {env, fields, requests} = overviewDns("ru");
  env.reply={ok:true};
  for (const key of ["ai_enabled","doh_enabled","gaming_enabled","unknown"]) await env.window.toggleQuickSdns(key);
  fields.qtProvider.value="dagami";
  env.reply={ok:false,error:"busy"};
  await env.window.changeQuickProvider("dagami");
  assert.equal(fields.qtProvider.value,"comss");
  await env.window.changeQuickProvider("invalid");
  env.lastStatus.rollback_armed=true;
  await env.window.toggleQuickSdns("ai_enabled");
  assert.deepEqual(JSON.parse(JSON.stringify(requests)),[
    ["smartdns",{ai_enabled:0}], ["smartdns",{doh_enabled:1}], ["smartdns",{gaming_enabled:0}],
    ["smartdns",{ai_provider:"dagami"}]
  ]);
});

test("hidden expert grids do no work on overview polls and use the current snapshot on entry", () => {
  const data = {present:true, families:[], boxes:[]};
  const traffic = [], catalog = [];
  const env = {activeTab:"overview", renderTraffic:d => traffic.push(d)};
  vm.runInNewContext(panelPart("function renderD2kOverview", "function flowSpeed"), env);
  env.renderD2kOverview(data);
  assert.deepEqual(traffic, [data]);
  const target = {classList:{toggle(){}}, getAttribute(){}, scrollIntoView(){}};
  Object.assign(env, {
    lastStatus:{d2k:data}, window:{innerWidth:1280}, TITLES:{d2k:["engine","engineHint"]},
    t:load("ru").t, $:()=>target, document:{querySelectorAll:()=>[]},
    syncSearchTimer(){}, syncWaves(){}, renderD2kOverview:d => catalog.push(d)
  });
  vm.runInNewContext(panelPart("window.openTab =", "function openOverviewTab"),env);
  env.window.openTab("d2k", true);
  assert.equal(env.activeTab,"d2k");
  assert.deepEqual(catalog,[data]);
});

test("overview keeps country controls in Expert and leaves the legacy probe API out of the UI", () => {
  const strip = html.slice(html.indexOf('<section class="kpi-strip">'), html.indexOf('<section id="d2kHero"'));
  assert.equal((strip.match(/class="kpi(?: |")/g) || []).length, 4);
  for (const action of ["add_group", "open_groups", "health_report", "warp_settings", "dns_settings"]) {
    assert.ok(strip.includes('data-act="' + action + '"'));
  }
  assert.doesNotMatch(strip, /onclick=/i);
  for (const id of ["grpYt", "grpTg", "grpIptv", "grpCustom", "nodeWarp", "nodeWan", "nodeDns",
    "nodeD2k", "nodeTelegram", "channelIface", "channelRate", "channelTraffic", "sdProvider",
    "sdAi", "sdDoh", "sdGames", "reserveStatus"]) {
    assert.ok(strip.includes('id="' + id + '"'), id);
  }
  assert.doesNotMatch(strip, /warpExitHeading|warpExitHint|warpDonor|warp_migrate_test|warpCliMissing/);
  assert.doesNotMatch(html + source, /warp_migrate_test/);
  assert.match(html.slice(html.indexOf('id="tab-expert"')), /id="warpExitHeading"/);
  assert.match(read("www/cgi-bin/api.cgi"), /warp_migrate_test\)/);
  assert.match(read("tools/warp-cli/README.md"), /warp-cli/);
});

function report(overrides = {}) {
  const checks = ["panel", "usque_proc", "usque_iface", "routes", "firewall", "warp_trace", "youtube",
    "wan_direct", "dns", "d2k_proc", "d2k_live", "telegram", "memory", "conntrack", "temp"].map(id => ({
      id, status: overrides[id] || "ok", detail: id === "wan_direct" ? "HTTP 200" : ""
    }));
  const count = state => checks.filter(c => c.status === state).length;
  return {ok: count("fail") === 0, ts: "10:30:20", passed: count("ok"), total: checks.length,
    warned: count("warn"), failed: count("fail"), checks};
}

function overview(lang) {
  const locale = load(lang);
  const fields = {}, calls = [], timers = new Map();
  const $ = id => fields[id] ||= {
    style: {}, dataset: {}, parentElement: {dataset:{}}, firstElementChild: {}, lastElementChild: {},
    append(dot, boundary, value) {
      assert.equal(boundary.tagName, "wbr");
      this.textContent += dot + value;
    },
    querySelector() { return {setAttribute() {}}; },
    toggleAttribute(key, value) { this[key] = value; },
    classList: {add(name) { this[name] = true; }, remove(name) { this[name] = false; },
      contains(name) { return !!this[name]; }}
  };
  $("qtProvider").options = [{value:"comss", textContent:"Comss.one"}, {value:"dns-ai", textContent:"DNS-AI"}];
  let clock = 0, token = 0;
  const env = {
    $, t:locale.t, check:locale.check, document:{documentElement:locale.root, createElement:tagName=>({tagName})}, window:{addEventListener(){}},
    disconnected:false, lastStatus:{last_selfcheck:report()}, lastSelfcheck:null, csrfToken:"token",
    isOpenWrt:false, winterChoice:false, activeTab:"overview", samples:{}, statusSample(){}, collectSamples(){},
    render(value) { env.lastStatus = value; }, showDisconnected(){ env.offline = true; },
    renderDnsCheck(value) { env.dns = value; }, renderSelfcheckResult(value) { env.modal = value; },
    toast(){ throw new Error("unexpected toast"); }, reply:{ok:true},
    setTimeout(fn, ms) { timers.set(++token,{fn, time:clock+ms}); return token; },
    clearTimeout(id) { timers.delete(id); },
    async fetch(url, opts) {
      if (opts.method !== "POST") return {ok:true, json:()=>env.status};
      assert.equal(opts.headers["X-FSR-Token"], "token");
      const action = url.split("action=")[1];
      calls.push(action);
      return {ok:true, json:() => action === "selfcheck" ? env.next() : env.reply};
    }
  };
  const code = confirmCode + panelPart("function fmtBytes", "function fmtUptime") +
    panelPart("function renderGroups", "let searchTimer") + panelPart("function dnsNumber", "function renderDnsOverview") +
    panelPart("function requestHealth()", "window.doBackup") + panelPart("async function poll()", "function schedulePoll()");
  vm.runInNewContext(code,env);
  function advance(ms) {
    clock += ms;
    for (const [id, pending] of timers) if (pending.time <= clock) {
      timers.delete(id);
      pending.fn();
    }
  }
  return {env, $, fields, calls, timers, advance, t:locale.t};
}

test("group rows distinguish preset counts, real coverage, d2ktg and excluded clients in all locales", () => {
  for (const lang of languages) {
    const {env, $, t} = overview(lang);
    const data = {config:{mod_telegram:1,mod_youtube_iptv:1,tg_backend:"usque"},
      presets:{telegram:7, youtube:8, iptv:2, custom:4, excluded:3},
      routed:{telegram:0, youtube:8, iptv:1, custom:4},
      active_tunnel:"usque0", usque:{health:"ok", up:true}};
    env.renderGroups(data,false);
    assert.equal($("routeYt").textContent, "WARP");
    assert.equal($("routeYt").dataset.health, "ok");
    assert.equal($("grpTg").textContent, 7);
    assert.equal($("routeTg").textContent, t("off"));
    assert.equal($("routeIptv").dataset.health, "degraded");
    assert.equal($("grpIptv").textContent, "1/2");
    assert.equal($("barIptv").style.width, "25%");
    assert.equal($("routeCustom").textContent, t("kpiExcluded", 3));
    data.active_tunnel = "opera0";
    data.usque.fail_open = true;
    data.config.tg_backend = "d2ktg";
    data.processes = [{name:"d2ktg",running:true}];
    env.renderGroups(data,true);
    assert.equal($("routeYt").textContent, "Opera");
    assert.equal($("routeTg").textContent, "D2K");
    assert.equal($("grpTg").textContent, 7);
    data.processes[0].running = false;
    data.config.mod_youtube_iptv = 0;
    env.renderGroups(data,false);
    assert.equal($("routeTg").dataset.health, "down");
    assert.equal($("routeYt").dataset.health, "");
    assert.equal($("routeYt").textContent, t("off"));
    env.renderGroups({},false);
    assert.equal($("grpIptv").textContent,"—");
    assert.equal($("routeCustom").textContent,"—");
    assert.equal($("barYt").style.width,"0%");
  }
});

test("active tunnel telemetry never mixes Opera, WARP and missing samples", () => {
  for (const lang of languages) {
    const {env, $, t} = overview(lang);
    const data = {config:{mod_youtube_iptv:1}, active_tunnel:"usque0",
      usque:{loc:"FI",colo:"HEL",health:"ok",iface:"usque0",transport:"h3",active_sni:"ya.ru",
        dl_mbps:12.56,ul_mbps:0,rx_bytes:1048576,tx_bytes:1048576},
      opera:{installed:true,tun_installed:true,region:"EU",auto_fallback:1}};
    env.renderChannel(data,false);
    assert.equal($("channelValue").textContent,"FI · HEL · H3");
    assert.equal($("channelIface").textContent,"usque0");
    assert.match($("channelRate").textContent,/↓ 12\.56\s+↑ 0$/);
    assert.equal($("channelTraffic").textContent,t("mb","2.0"));
    assert.equal($("reserveStatus").textContent,t("kpiReady")+" · EU");
    data.usque.loc = "";
    data.usque.transport = "h2";
    delete data.usque.rx_bytes;
    env.renderChannel(data,false);
    assert.equal($("channelValue").textContent,"HEL · H2");
    assert.equal($("channelTraffic").textContent,"—");
    data.active_tunnel = "opera0";
    data.usque.fail_open = true;
    Object.assign(data.opera,{running:true,tun_up:true,rx_bytes:512,tx_bytes:512,dl_mbps:0,ul_mbps:0.05});
    env.renderChannel(data,true);
    assert.equal($("channelIface").textContent,"opera0");
    assert.match($("channelRate").textContent,/↓ 0\s+↑ 0\.05/);
    assert.equal($("channelTraffic").textContent,t("flowVolume","1.0"));
    assert.doesNotMatch($("channelSni").textContent,/ya\.ru/);
    data.active_tunnel = "none";
    env.renderChannel(data,false);
    assert.equal($("channelIface").textContent,t("failOpen"));
    assert.equal($("channelRate").textContent,"—");
    assert.equal($("channelTraffic").textContent,"—");
  }
});

test("DNS KPI shows actual mode, active AI options and last check, not dormant saved flags", () => {
  for (const lang of languages) {
    const {env,$,t} = overview(lang);
    const config = {smartdns_mode:"local",mod_smartdns:1,smartdns_port:5454,
      smartdns_ai_enabled:1, smartdns_ai_provider:"dns-ai",smartdns_doh_enabled:0,smartdns_gaming_enabled:1};
    env.renderDnsKpi({config});
    assert.equal($("sdCardSub").textContent,t("localSmartDns"));
    assert.equal($("sdAddress").textContent,"127.0.0.1:5454");
    assert.equal($("sdProvider").textContent,"DNS-AI");
    assert.deepEqual(["sdAi","sdDoh","sdGames"].map(id=>$(id).hidden),[false,true,false]);
    config.smartdns_mode="external";
    config.external_dns_ip="192.0.2.1";
    env.renderDnsKpi({config});
    assert.equal($("sdAddress").textContent,config.external_dns_ip);
    assert.equal($("sdProvider").textContent,t("off"));
    assert.ok(["sdAi","sdDoh","sdGames"].every(id=>$(id).hidden));
    config.smartdns_mode="system";
    env.renderDnsKpi({config});
    assert.equal($("sdCardSub").textContent,t("systemDns"));
    assert.equal($("sdAddress").textContent,t("kpiRouterResolver"));
  }
});

test("12/15 names the failed component and reason, skips and missing data stay neutral in five languages", () => {
  for (const lang of languages) {
    const {env,$,t}=overview(lang);
    const broken = report({warp_trace:"fail", dns:"fail", telegram:"warn"});
    broken.checks.find(c=>c.id==="dns").detail = "не отвечает на 127.0.0.1:5354";
    env.renderHealth(broken);
    assert.equal($("healthKpi").textContent,"12 / 15");
    assert.equal($("healthKpi").parentElement.dataset.health,"down");
    assert.equal($("nodeWarp").firstElementChild.textContent,"WARP");
    assert.equal($("nodeWarp").lastElementChild.textContent,t("noReply"));
    assert.equal($("nodeDns").dataset.health,"down");
    assert.equal($("nodeDns").lastElementChild.textContent,t("noReply"));
    assert.equal($("sdCardSub").dataset.health,"down");
    assert.equal($("nodeTelegram").dataset.health,"degraded");
    assert.equal($("nodeTelegram").lastElementChild.textContent,t("kpiNoRoute"));
    assert.equal($("nodeWan").lastElementChild.textContent,"HTTP 200");
    assert.equal($("nodeD2k").dataset.health,"ok");
    const warning=report({youtube:"fail",d2k_live:"warn",memory:"warn",wan_direct:"skip"});
    warning.checks.find(c=>c.id==="youtube").detail = "HTTP 403 (870 мс)";
    env.renderHealth(warning);
    assert.equal($("nodeWarp").lastElementChild.textContent,"HTTP 403");
    assert.equal($("nodeWarp").firstElementChild.textContent,"YouTube");
    assert.equal($("nodeWan").dataset.health,"");
    assert.equal($("nodeOther").textContent,t("check_memory"));
    assert.equal($("nodeD2k").lastElementChild.textContent,t("kpiStale"));
    env.renderHealth(report({temp:"skip"}));
    assert.equal($("healthMark").hidden,true);
    assert.equal($("nodeOther").hidden,true);
    env.renderHealth(null);
    for(const id of ["Warp","Dns","Wan","Telegram","D2k"]) assert.equal($("node"+id).lastElementChild.textContent,"—");
    assert.equal($("sdCardSub").dataset.health,"");
  }
});

test("only successful service changes schedule a single trailing 3500 ms check with no modal", async () => {
  const {env, $, advance, timers, calls, t} = overview("ru");
  for(const action of ["test_ai_providers","warp_probe","confirm_net","check_all_updates","probe_site"]) {
    await env.apiPost(action);
  }
  env.reply={ok:false};
  await env.apiPost("set_warp_sni");
  assert.equal(timers.size,0);
  env.reply={ok:true};
  for(const action of ["toggle","smartdns","set_tg_backend","warp_apply","set_warp_sni","set_transport",
    "opera_toggle","opera_enable","opera_auto_fallback","opera_region","opera_scope","opera_geo_add","d2k_start","d2k_stop","d2k_restart"]) {
    await env.apiPost(action);
    assert.equal(timers.size,1,action);
    advance(300);
  }
  let resolve;
  const pending = new Promise(done => { resolve = done; });
  env.next = () => pending;
  advance(3199);
  assert.ok(!calls.includes("selfcheck"));
  advance(1);
  assert.equal($("healthSub").textContent,t("kpiRefreshing"));
  assert.equal($("scModal").classList.contains("open"),false);
  const current=env.requestHealth();
  resolve(report({warp_trace:"fail",telegram:"warn",dns:"fail"}));
  await current;
  assert.equal(calls.filter(a=>a==="selfcheck").length,1);
  assert.equal(env.lastStatus.last_selfcheck.ok,false);
  assert.equal($("healthKpi").textContent,"12 / 15");
  assert.equal($("healthSub").textContent,"10:30:20");
  assert.equal(env.dns,env.lastStatus.last_selfcheck);
  assert.equal(env.modal,undefined);
  assert.equal(timers.size,0);
});

test("manual and quiet checks join, further edits queue just one check and old status cannot overwrite it", async () => {
  const {env,calls,advance,timers} = overview("en");
  let release, old;
  env.status = new Promise(done=>{old=done;});
  const poll = env.poll();
  env.next = () => new Promise(done=>{release=done;});
  await env.apiPost("toggle");
  advance(3500);
  const first = env.window.runSelfcheck();
  assert.equal(first,env.window.runSelfcheck());
  await env.apiPost("warp_apply");
  advance(3500);
  await env.apiPost("d2k_restart");
  advance(3400);
  assert.equal(calls.filter(a=>a==="selfcheck").length,1);
  const result = report({youtube:"fail"});
  release(result);
  await first;
  assert.equal(env.modal,result);
  assert.equal(calls.filter(a=>a==="selfcheck").length,1);
  env.next = () => report({dns:"fail",youtube:"warn"});
  advance(100);
  await env.requestHealth();
  assert.equal(calls.filter(a=>a==="selfcheck").length,2);
  old({ok:true,last_selfcheck:report()});
  await poll;
  assert.equal(env.offline,undefined);
  assert.equal(env.lastStatus.last_selfcheck.passed,13);
  assert.equal(timers.size,0);
});

test("an expired debounce waits for the previous request, and invalid replies keep the previous time", async () => {
  const {env,$,calls,advance,t} = overview("fa");
  let done;
  env.next=()=>new Promise(resolve=>{done=resolve;});
  const first=env.requestHealth();
  await env.apiPost("toggle");
  advance(3500);
  assert.equal(calls.filter(x=>x==="selfcheck").length,1);
  env.next=()=>({ok:false,error:"busy"});
  done(report({wan_direct:"fail"}));
  await first;
  assert.equal(calls.filter(x=>x==="selfcheck").length,2);
  await env.requestHealth();
  assert.equal($("healthKpi").textContent,"14 / 15");
  assert.ok($("healthSub").textContent.includes("10:30:20"));
  assert.ok($("healthSub").textContent.includes(t("checkError")));
  assert.equal($("scModal").classList.contains("open"),false);
  env.next=()=>report();
  await env.requestHealth();
  assert.equal($("healthKpi").textContent,"15 / 15");
  assert.equal($("healthKpi").parentElement.dataset.health,"ok");
  assert.ok(!$("healthSub").textContent.includes(t("checkError")));
});

test("inconsistent diagnostics cannot turn the previous report green or break the next poll", async () => {
  const {env, $, t} = overview("ru");
  const previous = report({dns:"fail"});
  previous.checks.find(c=>c.id==="dns").detail = "ошибка резолва";
  env.lastStatus.last_selfcheck = previous;
  env.next = () => ({...previous, passed:15});
  await env.requestHealth();
  assert.equal($("healthKpi").textContent, "14 / 15");
  assert.equal($("nodeDns").lastElementChild.textContent, t("resolveError"));
  assert.ok($("healthSub").textContent.includes(t("checkError")));
  env.status = {ok:true, last_selfcheck:{checks:[null], passed:1, total:1}};
  await env.poll();
  assert.equal(env.offline, undefined);
  assert.equal(env.lastStatus.last_selfcheck, previous);
  env.status = {ok:true, last_selfcheck:{...report(), ts:"11:00:00"}};
  await env.poll();
  env.renderHealth(env.lastStatus.last_selfcheck);
  assert.equal($("healthKpi").textContent, "15 / 15");
  assert.equal($("healthSub").textContent, "11:00:00");
});

test("all five guides use the packaged version, the same installation commands and local screenshots", () => {
  const version = read("scripts/lib.sh").match(/^FSR_VERSION=([0-9.]+)$/m)[1];
  const guides = languages.map(lang => lang === "ru" ? "README.md" : "README." + lang + ".md");
  const commands = text => text.match(/```sh\n[\s\S]*?\n```/g);
  const reference = commands(read(guides[0]));
  for (const file of guides) {
    const guide = read(file);
    const intro = guide.split("<details>")[0];
    assert.ok(intro.includes("# FSR v" + version), file);
    assert.ok(intro.includes("fsr-v" + version + ".tar.gz"), file);
    for (const link of guides) {
      if (link !== file) assert.ok(intro.includes('href="' + link + '"'), file + " -> " + link);
    }
    assert.deepEqual(commands(guide), reference, file);
    for (const key of ["--skip-d2k","latest.json","-awg","awg.json","0600","OPERA_SCOPE=geo","OPERA_SCOPE=all","OPERA_VIA_WARP=1","geo_exit.list","-server-selection first","LuCI","claude.com","antigravity.google","cloudcode-pa.googleapis.com","daily-cloudcode-pa.googleapis.com"]) {
      assert.ok(guide.includes(key),file+" -> "+key);
    }
    assert.doesNotMatch(intro, /--takeover-usque|opera-last\.log|GOMEMLIMIT|scripts\/build-release\.sh/);
    assert.doesNotMatch(guide, /VPN Gate/);
    for (const keyword of ["WireGuard", "SOCKS5"]) assert.ok(intro.includes(keyword), file + " -> " + keyword);
    for (const name of ["autopilot-dark", "autopilot-light", "expert-d2k", "health-issues",
                        "country-dark", "country-light", "country-mobile", "country-rtl",
                        "expert-mobile", "desktop-ar", "desktop-fa", "mobile-fa", "snow-globe-dark", "snow-globe-light", "snow-globe-shake",
                        "winter-d2k", "winter-d2k-dark", "winter-d2k-light", "probe-cs2", "probe-fa",
                        "foreign-overview", "foreign-exit", "geo-service", "geo-single", "foreign-rtl",
                        "awg-home-dark", "awg-home-light", "awg-transport-dark", "awg-transport-light",
                        "d2k-single", "d2k-all", "opera-dns-cache", "d2k-log-report",
    "router-normal-dark", "router-normal-light", "router-high-dark", "router-high-light"]) {
      const shot = "docs/screenshots/" + name + ".png";
      assert.ok(guide.includes(shot) && fs.existsSync(path.join(__dirname, "..", shot)), file + " -> " + shot);
    }
  }
});
