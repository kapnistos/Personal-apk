(function (boot) {
  'use strict';
  var calls = new Map(), nextId = 1, up = window.parent;
  var listeners = { refresh: [], change: [], theme: [] };
  var post = up.postMessage.bind(up);
  // Ways to talk to the outside that the page policy does not cover.
  ['RTCPeerConnection', 'webkitRTCPeerConnection', 'RTCDataChannel', 'WebTransport'].forEach(function (k) {
    try { Object.defineProperty(window, k, { value: undefined, configurable: false, writable: false }); } catch (_) {}
  });

  function call(method, args) {
    return new Promise(function (ok, no) {
      var id = nextId++;
      calls.set(id, [ok, no]);
      post({ ember: 1, id: id, method: method, args: args }, '*');
    });
  }
  function clone(v) { return v === undefined || v === null ? v : JSON.parse(JSON.stringify(v)); }

  // ---- cards side by side in the app's own grid or row: that one sets the room between them, not the stylesheet
  document.addEventListener('DOMContentLoaded', function () {
    var own = ['[style*="display:grid"]', '[style*="display: grid"]'];
    function look(rules) {
      for (var i = 0; i < rules.length; i++) {
        var r = rules[i], s = r.style;
        if (r.selectorText && s && (/grid/.test(s.display) || (/flex/.test(s.display) && (s.rowGap || !/column/.test(s.flexDirection))))) own.push(r.selectorText);
        else if (r.cssRules && !r.selectorText) look(r.cssRules);
      }
    }
    try {
      for (var i = 0; i < document.styleSheets.length; i++) look(document.styleSheets[i].cssRules);
      var el = document.createElement('style');
      el.textContent = ':where(' + own.join(', ') + ') > :where(.card, .list, .grid, .stack) { margin-top: 0; }';
      var first = document.head.querySelector('style');
      first ? first.after(el) : document.head.appendChild(el);
    } catch (_) {}
  });

  // ---- problems, so Ember can show and repair them
  var seen = new Set();
  function problem(text) {
    text = String(text).slice(0, 600);
    if (seen.has(text) || seen.size > 20) return;
    seen.add(text);
    call('problem', text).catch(function () {});
  }
  window.addEventListener('error', function (e) {
    if (e.target && e.target !== window && e.target.tagName) {
      problem('Could not load a <' + e.target.tagName.toLowerCase() + '>. Everything must be inside the one file.');
      return;
    }
    // Safari's engine hides the details of an error in a sandboxed page.
    if (!e.error && /^Script error/.test(e.message)) {
      problem('Script error, with no details on this device. Something throws while loading or when a button is pressed.');
      return;
    }
    var where = e.lineno ? ' (line ' + Math.max(1, e.lineno - boot.lines) + ')' : '';
    problem((e.error && e.error.name ? e.error.name + ': ' + e.error.message : e.message) + where);
  }, true);
  window.addEventListener('unhandledrejection', function (e) {
    var r = e.reason;
    if (r && r.ember) return; // A refusal from Ember (no connection, not allowed) is not a bug in the app.
    problem('Unhandled promise rejection: ' + (r && r.message ? r.message : r));
  });
  document.addEventListener('securitypolicyviolation', function (e) {
    problem('Blocked by Ember: ' + e.effectiveDirective + ' ' + e.blockedURI +
      '. Use inline code only, and ember.fetch for the web.');
  });

  window.addEventListener('message', function (e) {
    var m = e.data;
    if (e.source !== up || !m || m.ember !== 1) return;
    if (m.id) {
      var c = calls.get(m.id);
      if (!c) return;
      calls.delete(m.id);
      if (m.error) { var err = new Error(m.error); err.ember = true; c[1](err); } else c[0](m.value);
      return;
    }
    if (m.event === 'theme') { paint(m.value); fire('theme', m.value); }
    if (m.event === 'data') {
      // Something being saved right now is newer than what just came in.
      var fresh = new Map(Object.entries(m.value || {}));
      saving.forEach(function (_, k) { if (data.has(k)) fresh.set(k, data.get(k)); else fresh.delete(k); });
      data = fresh;
      fire('change').catch(function (e) { if (!(e && e.ember)) problem('onChange failed: ' + (e && e.message ? e.message : e)); });
    }
    if (m.event === 'refresh') refresh();
    if (m.event === 'try') tryOut();
  });
  function fire(name, v) {
    return Promise.all(listeners[name].map(function (f) {
      return Promise.resolve().then(function () { return f(v); });
    }));
  }
  function refresh() {
    fire('refresh').then(function () { return call('refreshed', true); }, function (e) {
      if (!(e && e.ember)) problem('onRefresh failed: ' + (e && e.message ? e.message : e));
      return call('refreshed', false);
    }).catch(function () {});
  }

  // ---- look
  function paint(t) {
    var r = document.documentElement;
    r.classList.toggle('dark', !!t.dark);
    Object.keys(t.colors).forEach(function (k) { r.style.setProperty('--' + k, t.colors[k]); });
    ember.theme = t;
  }

  // ---- the app's own data
  var data = new Map(Object.entries(boot.data || {}));
  var saving = new Map();
  function save(key, method, args) {
    saving.set(key, (saving.get(key) || 0) + 1);
    var done = function () { var n = saving.get(key) - 1; if (n > 0) saving.set(key, n); else saving.delete(key); };
    var p = call(method, args);
    p.then(done, function (e) { done(); if (e && e.ember) call('toast', 'Not saved: ' + e.message).catch(function () {}); });
    return p;
  }
  function write(key, value) {
    key = String(key);
    if (value === undefined) value = null;
    data.set(key, clone(value));
    return save(key, 'set', { key: key, value: value });
  }
  function erase(key) { key = String(key); data.delete(key); return save(key, 'remove', { key: key }); }
  var store = {
    get: function (key, fallback) { return data.has(String(key)) ? clone(data.get(String(key))) : fallback; },
    set: write,
    remove: erase,
    keys: function () { return Array.from(data.keys()).filter(function (k) { return k.indexOf('/') < 0; }); }
  };
  function uid() { return Date.now().toString(36) + Math.random().toString(36).slice(2, 8); }
  function collection(name) {
    name = String(name).replace(/\//g, '-');
    var pre = name + '/';
    return {
      list: function () {
        var out = [];
        data.forEach(function (v, k) { if (k.indexOf(pre) === 0 && v && typeof v === 'object') out.push(clone(v)); });
        return out.sort(function (a, b) { return (a.createdAt || 0) - (b.createdAt || 0); });
      },
      get: function (id) { return clone(data.get(pre + id)); },
      add: function (rec) {
        var r = Object.assign({}, rec, { id: (rec && rec.id) ? String(rec.id) : uid(), createdAt: (rec && rec.createdAt) || Date.now() });
        write(pre + r.id, r);
        return clone(r);
      },
      update: function (id, patch) {
        var r = Object.assign({}, data.get(pre + id) || { createdAt: Date.now() }, patch, { id: String(id) });
        write(pre + id, r);
        return clone(r);
      },
      remove: function (id) { return erase(pre + id); },
      clear: function () { this.list().forEach(function (r) { erase(pre + r.id); }); }
    };
  }
  // A sandboxed page has no localStorage; code that uses it out of habit still works and is saved.
  function fakeStorage(prefix, keep) {
    var m = new Map();
    if (keep) data.forEach(function (v, k) { if (k.indexOf(prefix) === 0) m.set(k.slice(prefix.length), String(v)); });
    return {
      getItem: function (k) { k = String(k); return m.has(k) ? m.get(k) : null; },
      setItem: function (k, v) { m.set(String(k), String(v)); if (keep) write(prefix + k, String(v)); },
      removeItem: function (k) { m.delete(String(k)); if (keep) erase(prefix + k); },
      clear: function () { if (keep) m.forEach(function (_, k) { erase(prefix + k); }); m.clear(); },
      key: function (i) { return Array.from(m.keys())[i] || null; },
      get length() { return m.size; }
    };
  }
  try {
    Object.defineProperty(window, 'localStorage', { value: fakeStorage('local/', true) });
    Object.defineProperty(window, 'sessionStorage', { value: fakeStorage('', false) });
  } catch (_) {}

  // ---- charts in the app's colours
  var NS = 'http://www.w3.org/2000/svg';
  function el(tag, attrs, text) {
    var n = document.createElementNS(NS, tag);
    Object.keys(attrs).forEach(function (k) { n.setAttribute(k, attrs[k]); });
    if (text !== undefined) n.textContent = text;
    return n;
  }
  var tones = ['var(--accent)', '#E2703A', '#1F9D6B', '#B5487A', '#CF9418', '#7A5BC0', '#2D8C9E', '#8A8478'];
  function short(v) {
    var a = Math.abs(v);
    if (a >= 1e6) return +(v / 1e6).toFixed(1) + 'M';
    if (a >= 1e4) return +(v / 1e3).toFixed(1) + 'k';
    return String(+v.toFixed(a < 10 ? 2 : a < 100 ? 1 : 0));
  }
  function chart(target, o) {
    var box = typeof target === 'string' ? document.querySelector(target) : target;
    if (!box) throw new Error('ember.chart: there is no element ' + target);
    o = o || {};
    var labels = (o.labels || []).map(String);
    var series = (o.series || [{ values: o.values || [] }]).map(function (s) {
      return Array.isArray(s) ? { values: s } : s;
    });
    series.forEach(function (s) { s.values = (s.values || []).map(function (v) { return v === null || v === undefined || isNaN(v) ? null : +v; }); });
    box.textContent = '';
    var all = [].concat.apply([], series.map(function (s) { return s.values; })).filter(function (v) { return v !== null; });
    if (!all.length) {
      var none = document.createElement('div');
      none.className = 'empty'; none.textContent = o.empty || 'Nothing to show yet';
      box.appendChild(none); return;
    }
    var W = Math.max(240, box.clientWidth || 320), H = o.height || 180;
    var svg = el('svg', { viewBox: '0 0 ' + W + ' ' + H, width: '100%', height: H, role: 'img', 'aria-label': o.title || 'Chart' });
    if (o.type === 'donut') {
      var vals = series[0].values.map(function (v) { return Math.max(0, v || 0); });
      var sum = vals.reduce(function (a, b) { return a + b; }, 0) || 1, at = 0, R = H / 2 - 14, C = 2 * Math.PI * R;
      vals.forEach(function (v, i) {
        var len = v / sum * C;
        svg.appendChild(el('circle', { cx: H / 2, cy: H / 2, r: R, fill: 'none', 'stroke-width': 18, stroke: tones[i % tones.length],
          'stroke-dasharray': Math.max(0, len - 2) + ' ' + (C - Math.max(0, len - 2)), 'stroke-dashoffset': -at, transform: 'rotate(-90 ' + H / 2 + ' ' + H / 2 + ')' }));
        at += len;
        if (i < 7) {
          svg.appendChild(el('rect', { x: H + 8, y: 14 + i * 22, width: 10, height: 10, rx: 3, fill: tones[i % tones.length] }));
          svg.appendChild(el('text', { x: H + 24, y: 23 + i * 22, 'font-size': 12.5, fill: 'var(--ink)' }, (labels[i] || '') + '  ' + short(v)));
        }
      });
      box.appendChild(svg); return;
    }
    var bars = o.type === 'bar';
    var lo = Math.min.apply(null, all), hi = Math.max.apply(null, all);
    if (bars || o.zero) { lo = Math.min(0, lo); hi = Math.max(0, hi); }
    if (lo === hi) { hi += Math.abs(hi) * .1 || 1; if (!bars) lo -= Math.abs(lo) * .1 || 1; }
    var L = 38, B = 22, T = 10, n = Math.max(labels.length, series[0].values.length);
    var y = function (v) { return T + (hi - v) / (hi - lo) * (H - T - B); };
    var step = (W - L - 6) / n, x = function (i) { return bars || n < 2 ? L + step * (i + .5) : L + 4 + (W - L - 12) * i / (n - 1); };
    [lo, (lo + hi) / 2, hi].forEach(function (v) {
      svg.appendChild(el('line', { x1: L, x2: W, y1: y(v), y2: y(v), stroke: 'var(--line)', 'stroke-width': 1 }));
      svg.appendChild(el('text', { x: L - 6, y: y(v) + 4, 'text-anchor': 'end', 'font-size': 11, fill: 'var(--muted)' }, short(v)));
    });
    var every = Math.ceil(n / Math.max(2, Math.floor((W - L) / 52)));
    labels.forEach(function (t, i) {
      if (i % every) return;
      svg.appendChild(el('text', { x: x(i), y: H - 6, 'text-anchor': i === 0 && !bars ? 'start' : 'middle', 'font-size': 11, fill: 'var(--muted)' }, t.slice(0, 9)));
    });
    series.forEach(function (s, k) {
      var tone = tones[k % tones.length];
      if (bars) {
        var w = Math.min(34, step * .7 / series.length);
        s.values.forEach(function (v, i) {
          if (v === null) return;
          var top = Math.min(y(v), y(0)), tall = Math.max(v === 0 ? 0 : 2, Math.abs(y(v) - y(0)));
          svg.appendChild(el('rect', { x: x(i) - w * series.length / 2 + k * w + 1, y: top, width: Math.max(1, w - 2), height: tall, rx: Math.min(5, w / 3), fill: tone }));
        });
        return;
      }
      var d = '', gap = true;
      s.values.forEach(function (v, i) {
        if (v === null) { gap = true; return; }
        d += (gap ? 'M' : 'L') + x(i).toFixed(1) + ' ' + y(v).toFixed(1); gap = false;
      });
      svg.appendChild(el('path', { d: d, fill: 'none', stroke: tone, 'stroke-width': 2.4, 'stroke-linejoin': 'round', 'stroke-linecap': 'round' }));
      if (n <= 24) s.values.forEach(function (v, i) { if (v !== null) svg.appendChild(el('circle', { cx: x(i), cy: y(v), r: 3, fill: tone })); });
    });
    box.appendChild(svg);
  }

  function iso(d) {
    d = d ? new Date(d) : new Date();
    return d.getFullYear() + '-' + String(d.getMonth() + 1).padStart(2, '0') + '-' + String(d.getDate()).padStart(2, '0');
  }

  var ember = {
    app: boot.app, currency: boot.currency, locale: boot.locale, userName: boot.userName, theme: boot.theme,
    store: store,
    collection: collection,
    read: function (what, args) { return call('read', { what: what, args: args || {} }); },
    propose: function (type, fields) { return call('propose', { type: type, fields: fields || {} }); },
    fetch: function (url, o) { return call('fetch', { url: String(url), as: (o && o.as) || 'json' }); },
    ai: function (prompt, o) { return call('ai', { prompt: String(prompt), json: !!(o && o.json) }); },
    toast: function (t) { return call('toast', String(t)); },
    confirm: function (t, o) { return call('confirm', { text: String(t), yes: (o && o.yes) || 'OK', danger: !!(o && o.danger) }); },
    prompt: function (t, o) { return call('prompt', { text: String(t), value: String((o && o.value) || ''), number: !!(o && o.number) }); },
    copy: function (t) { return call('copy', String(t)); },
    openLink: function (u) { return call('openLink', String(u)); },
    haptic: function () { return call('haptic', null); },
    status: function (t) { return call('status', t ? String(t).slice(0, 60) : ''); },
    card: function (c) { return call('card', c || null); },
    onRefresh: function (f) { listeners.refresh.push(f); },
    onChange: function (f) { listeners.change.push(f); },
    onTheme: function (f) { listeners.theme.push(f); },
    today: function () { return iso(); },
    date: iso,
    money: function (v) {
      return new Intl.NumberFormat(boot.locale, { style: 'currency', currency: boot.currency }).format(v);
    },
    chart: chart
  };
  Object.defineProperty(window, 'ember', { value: ember });
  // The browser's own boxes do nothing in here; keep them from failing silently.
  window.alert = function (t) { ember.toast(t); };
  window.confirm = function () { problem('window.confirm does not work here; use await ember.confirm(text).'); return false; };
  window.prompt = function () { problem('window.prompt does not work here; use await ember.prompt(text).'); return null; };
  document.addEventListener('click', function (e) {
    var a = e.target.closest && e.target.closest('a[href]');
    if (!a) return;
    var href = a.getAttribute('href');
    if (/^https?:/i.test(href)) { e.preventDefault(); ember.openLink(href); }
  });
  document.addEventListener('submit', function (e) { e.preventDefault(); }, true);
  paint(boot.theme);

  // ---- the check after building: does it draw, and does it survive being used?
  function wait(ms) { return new Promise(function (r) { setTimeout(r, ms); }); }
  function shown(n) { return n.offsetWidth > 0 && n.offsetHeight > 0 && !n.disabled; }
  function tryOut() {
    var fill = function () {
      document.querySelectorAll('input, textarea, select').forEach(function (n) {
        if (!shown(n) || n.readOnly) return;
        if (n.tagName === 'SELECT') { if (n.options.length > 1) n.selectedIndex = 1; }
        else if (/^(checkbox|radio|file|button|submit)$/.test(n.type)) return;
        else if (n.value) return;
        else n.value = n.type === 'number' || n.type === 'range' || n.inputMode === 'decimal' || n.inputMode === 'numeric' ? '5'
          : n.type === 'date' ? iso() : n.type === 'time' ? '10:30' : n.type === 'month' ? iso().slice(0, 7)
          : n.type === 'color' ? '#1a63ff' : n.type === 'datetime-local' ? iso() + 'T10:30' : n.type === 'url' ? 'https://example.com' : 'Test';
        n.dispatchEvent(new Event('input', { bubbles: true }));
        n.dispatchEvent(new Event('change', { bubbles: true }));
      });
    };
    (async function () {
      await wait(400);
      var text = (document.body.innerText || '').trim().length, marks = document.querySelectorAll('svg, canvas, img, button, input').length;
      if (!text && !marks) problem('The page is empty: nothing was drawn on screen.');
      var toldWide = false;
      var width = function () {
        var wide = document.documentElement.scrollWidth - window.innerWidth;
        if (wide <= 8 || toldWide) return;
        toldWide = true;
        problem('The page is ' + wide + 'px wider than the screen, so it scrolls sideways. Fit it to a 360px wide phone.');
      };
      width();
      var done = new Set();
      for (var i = 0; i < 40; i++) {
        fill();
        // Tabs come last: the first one would hide the form the other buttons belong to.
        var all = Array.from(document.querySelectorAll('button, [role=button], .btn, .tabs > *'));
        var tab = function (b) { return b.closest('.tabs, [role=tablist], nav') !== null; };
        var next = all.filter(function (b) { return !tab(b); }).concat(all.filter(tab)).find(function (b) {
          var key = (b.id || '') + '|' + (b.className || '') + '|' + (b.innerText || b.getAttribute('aria-label') || '').slice(0, 30);
          if (done.has(key) || !shown(b)) return false;
          done.add(key); return true;
        });
        if (!next) break;
        next.click();
        await wait(60);
        width();
      }
      await fire('refresh').catch(function (e) { if (!(e && e.ember)) problem('onRefresh failed: ' + (e && e.message ? e.message : e)); });
      await wait(200);
      call('tried', { clicked: done.size, text: text });
    })().catch(function (e) { problem('The check failed: ' + e.message); call('tried', { clicked: 0, text: 0 }); });
  }

  // A timer and not an animation frame: pages out of sight are never drawn, so they get no frames.
  window.addEventListener('load', function () { setTimeout(function () { call('ready', null); }, 50); });
})(/*BOOT*/);
