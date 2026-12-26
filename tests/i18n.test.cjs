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
  const region = html.match(/<select id="operaRegion"[\s\S]*?<\/select>/)[0];
  for (const lang of languages) {
    const { t, message, check } = load(lang);
    for (const code of ["EU", "AM", "AS"]) {
      assert.ok(region.includes('value="' + code + '" data-i18n="opera' + code + '"'));
      assert.match(t("opera" + code), new RegExp("\\(" + code + "\\)"));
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
