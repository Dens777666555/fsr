'use strict';
'require view';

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
    const attrs = { lang: lang, dir: lang === 'ar' || lang === 'fa' ? 'rtl' : 'ltr' };
    if (!embed) {
      attrs['class'] = 'cbi-section';
      return E('div', attrs, [E('h3', {}, 'FSR'), E('p', {}, text[1]), link]);
    }
    return E('div', attrs, [
      E('p', { style: 'margin: 0 0 .5em' }, [link]),
      E('iframe', {
        title: 'FSR', src: base + '/', referrerpolicy: 'no-referrer',
        style: 'display: block; width: 100%; height: calc(100vh - 110px); min-height: 650px; border: none'
      })
    ]);
  }
});
