// Development only. No packages or network access needed.
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const read = file => fs.readFileSync(path.join(__dirname, "..", file), "utf8");
const html = read("www/index.html");
const source = read("www/i18n.js");
const languages = ["ru", "en", "zh", "ar"];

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

test("offline script, installer, dictionary coverage and matching placeholders", () => {
  assert.match(html, /<script src="\/i18n\.js(?:\?[^"]*)?"><\/script>/);
  assert.doesNotMatch(html, /<(?:script|link)\b[^>]+(?:src|href)="(?:https?:)?\/\//i);
  assert.match(read("install.sh"), /cp .*"\$SRC_DIR\/www\/i18n\.js".*\/opt\/share\/fsr\/www\//);
  const keys = new Set();
  const slots = s => (s.match(/\{\d+\}/g) || []).sort();
  for (const [, key, json] of source.matchAll(/^\s*(\w+): (\[".*"\]),$/gm)) {
    const row = JSON.parse(json);
    assert.ok(!keys.has(key), "duplicate key " + key);
    keys.add(key);
    assert.equal(row.length, languages.length, key);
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

test("CGI errors and probe details are translated for display without changing raw values", () => {
  const errors = Array.from(read("www/cgi-bin/api.cgi").matchAll(/"error":"([^"]+)"/g),
    m => m[1].replace("%s", "8080"));
  assert.ok(errors.length);
  for (const lang of ["en", "zh", "ar"]) {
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
