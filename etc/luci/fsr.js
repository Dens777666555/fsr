'use strict';
'require view';
'require rpc';
'require poll';

const rc = {
  init: rpc.declare({ object: 'rc', method: 'init', params: ['name', 'action'], reject: true }),
  list: rpc.declare({ object: 'rc', method: 'list', params: ['name'], reject: true }),
  access: rpc.declare({ object: 'session', method: 'access',
    params: ['scope', 'object', 'function'], expect: { access: false }, reject: true })
};

return view.extend({
  handleSaveApply: null,
  handleSave: null,
  handleReset: null,

  render: function() {
    const messages = {
      ru: ['Открыть в новой вкладке', 'Панель FSR работает по HTTP. Браузер блокирует её внутри LuCI по HTTPS. Откройте панель в отдельной вкладке.', 'Открыть панель FSR'],
      en: ['Open in a new tab', 'FSR uses HTTP. Your browser blocks it inside LuCI over HTTPS. Open the panel in a separate tab.', 'Open FSR panel'],
      zh: ['在新标签页中打开', 'FSR 面板使用 HTTP。通过 HTTPS 访问 LuCI 时，浏览器会阻止嵌入该面板。请在新标签页中打开。', '打开 FSR 面板'],
      ar: ['فتح في علامة تبويب جديدة', 'تستخدم لوحة FSR بروتوكول HTTP. يمنع المتصفح عرضها داخل LuCI عند استخدام HTTPS. افتح اللوحة في علامة تبويب منفصلة.', 'فتح لوحة FSR'],
      fa: ['باز کردن در زبانهٔ جدید', 'پنل FSR از HTTP استفاده می‌کند. هنگام اتصال به LuCI از طریق HTTPS، مرورگر نمایش پنل را در این صفحه مسدود می‌کند. پنل را در زبانه‌ای جداگانه باز کنید.', 'باز کردن پنل FSR']
    };
    const locale = (document.documentElement.lang || navigator.language || 'en').toLowerCase().split(/[-_]/)[0];
    const lang = Object.prototype.hasOwnProperty.call(messages, locale) ? locale : 'en';
    const text = messages[lang];
    const base = 'http://' + window.location.hostname + ':__FSR_PORT__';
    const embed = window.location.protocol === 'http:';
    const link = E('a', {
      'class': 'btn cbi-button cbi-button-action', href: base + '/', target: '_blank',
      rel: 'noopener noreferrer', style: 'white-space: normal; height: auto; overflow-wrap: anywhere'
    }, embed ? text[0] : [text[2] + ' (', E('bdi', { dir: 'ltr' }, base), ')']);
    const labels = {
      ru: ['Проверяю панель…', 'Панель доступна', 'Панель недоступна', 'Перезапустить FSR', 'Запустить FSR', 'Запускаю FSR…', 'Не удалось перезапустить FSR', 'Нет прав на перезапуск', 'Служба FSR запущена', 'Статус службы неизвестен'],
      en: ['Checking panel…', 'Panel online', 'Panel unavailable', 'Restart FSR', 'Start FSR', 'Starting FSR…', 'Could not restart FSR', 'No permission to restart', 'FSR service running', 'Service status unknown'],
      zh: ['正在检查面板…', '面板在线', '面板不可用', '重启 FSR', '启动 FSR', '正在启动 FSR…', '无法重启 FSR', '没有重启权限', 'FSR 服务正在运行', '服务状态未知'],
      ar: ['جارٍ فحص اللوحة…', 'اللوحة متاحة', 'اللوحة غير متاحة', 'إعادة تشغيل FSR', 'تشغيل FSR', 'جارٍ تشغيل FSR…', 'تعذرت إعادة تشغيل FSR', 'لا توجد صلاحية لإعادة التشغيل', 'خدمة FSR قيد التشغيل', 'حالة الخدمة غير معروفة'],
      fa: ['در حال بررسی پنل…', 'پنل در دسترس است', 'پنل در دسترس نیست', 'راه‌اندازی مجدد FSR', 'اجرای FSR', 'در حال اجرای FSR…', 'راه‌اندازی مجدد FSR ناموفق بود', 'اجازهٔ راه‌اندازی مجدد ندارید', 'سرویس FSR در حال اجراست', 'وضعیت سرویس نامشخص است']
    }[lang];
    const attrs = { lang: lang, dir: lang === 'ar' || lang === 'fa' ? 'rtl' : 'ltr' };
    const status = E('span', { role: 'status', 'aria-live': 'polite' }, labels[0]);
    const button = E('button', {
      type: 'button', 'class': 'btn cbi-button cbi-button-action', click: restart
    }, labels[3]);
    const bar = E('div', {
      style: 'display:flex;flex-wrap:wrap;align-items:center;gap:.55em;margin:0 0 .6em'
    }, embed ? [button, status, link] : [link, button, status]);
    const frame = embed ? E('iframe', {
      title: 'FSR', referrerpolicy: 'no-referrer',
      style: 'display: none; width: 100%; height: calc(100vh - 110px); min-height: 650px; border: none'
    }) : null;
    if (embed) link.style.marginInlineStart = 'auto';
    else attrs['class'] = 'cbi-section';

    let busy = false, allowed = false, generation = 0;
    const delay = ms => new Promise(resolve => setTimeout(resolve, ms));

    function show(state, message) {
      status.textContent = message || labels[state === null ? 9 : state ? (embed ? 1 : 8) : 2];
      button.textContent = labels[state === false ? 4 : 3];
      button.disabled = busy || !allowed;
      if (frame) {
        frame.style.display = state ? 'block' : 'none';
        if (state && !frame.hasAttribute('src')) frame.src = base + '/';
        if (!state && frame.hasAttribute('src')) frame.removeAttribute('src');
      }
    }

    function probe() {
      // HTTPS LuCI must never make a mixed-content request to the HTTP panel.
      // LuCI's standard startup ACL grants rc.list, not procd service.list.
      // Report service state only. It is not a browser reachability test.
      if (!embed) return rc.list('fsr').then(data =>
        data.fsr && typeof data.fsr.running === 'boolean' ? data.fsr.running : null
      ).catch(() => null);
      // An iframe's load event also fires for browser error pages. Check a
      // small FSR asset without CORS, referrers or access to iframe contents.
      return new Promise(resolve => {
        const image = new Image();
        const timer = setTimeout(() => finish(false), 3500);
        function finish(up) {
          clearTimeout(timer);
          image.onload = image.onerror = null;
          resolve(up);
        }
        image.referrerPolicy = 'no-referrer';
        image.onload = () => finish(true);
        image.onerror = () => finish(false);
        image.src = base + '/favicon.svg?luci=' + Date.now();
      });
    }

    function refresh() {
      if (busy) return;
      const id = ++generation;
      return probe().then(state => {
        if (generation === id) show(state);
      });
    }

    async function restart() {
      if (!allowed || busy) return;
      busy = true;
      generation++;
      show(null, labels[5]);
      let state = null, failed = false;
      try {
        const result = await rc.init('fsr', 'restart');
        if (typeof result === 'number' && result !== 0) throw new Error();
        for (let i = 0; i < 8 && !state; i++) {
          await delay(1200);
          state = await probe();
        }
      } catch (_) {
        failed = true;
        state = await probe();
      } finally {
        busy = false;
        show(state, failed ? labels[6] : null);
      }
    }

    button.disabled = true;
    if (L.hasViewPermission() !== false) {
      rc.access('ubus', 'rc', 'init').then(granted => {
        allowed = granted === true;
        button.disabled = !allowed || busy;
        if (!allowed) button.title = labels[7];
      }).catch(() => { button.title = labels[7]; });
    } else button.title = labels[7];
    refresh();
    poll.add(function check() {
      if (!bar.isConnected) return poll.remove(check);
      return refresh();
    }, 10);
    return E('div', attrs, embed ? [bar, frame] :
      [E('h3', {}, 'FSR'), E('p', {}, text[1]), bar]);
  }
});
