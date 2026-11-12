/* MTune 控制台 · 原生 JS，无外部依赖、无构建工具、离线可用 */
(function () {
  'use strict';

  var TOKEN_KEY = 'mtune_admin_token';
  var THEME_KEY = 'mtune_theme';
  var token = localStorage.getItem(TOKEN_KEY) || '';
  var currentPage = 'overview';
  var healthTimer = null;
  var deviceTimer = null;

  var $ = function (s) { return document.querySelector(s); };
  var $$ = function (s) { return Array.prototype.slice.call(document.querySelectorAll(s)); };
  var esc = function (v) {
    return String(v == null ? '' : v).replace(/[&<>"']/g, function (c) {
      return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c];
    });
  };

  var TITLES = {
    overview: '概览', devices: '设备', feedback: '问题反馈',
    announcement: '公告编辑', download: '下载授权', exclusive: '专属 ID 管理',
    qishui: '汽水音乐配置', diagnostics: '接口自检'
  };

  // ---------------- 主题（深浅双主题 + 记忆 + 跟随系统） ----------------
  var mql = window.matchMedia ? window.matchMedia('(prefers-color-scheme: dark)') : null;
  function storedTheme() {
    try { var v = localStorage.getItem(THEME_KEY); return (v === 'light' || v === 'dark') ? v : null; }
    catch (e) { return null; }
  }
  function systemTheme() { return mql && mql.matches ? 'dark' : 'light'; }
  function currentTheme() {
    return document.documentElement.getAttribute('data-theme') === 'dark' ? 'dark' : 'light';
  }
  function applyTheme(t) {
    document.documentElement.setAttribute('data-theme', t);
    var meta = document.querySelector('meta[name="theme-color"]');
    if (meta) meta.setAttribute('content', t === 'dark' ? '#0e121b' : '#f5f7fa');
    var btn = $('#theme-toggle');
    if (btn) {
      var label = t === 'dark' ? '切换到浅色主题' : '切换到深色主题';
      btn.setAttribute('aria-label', label);
      btn.title = label;
    }
  }
  if ($('#theme-toggle')) {
    $('#theme-toggle').addEventListener('click', function () {
      var next = currentTheme() === 'dark' ? 'light' : 'dark';
      try { localStorage.setItem(THEME_KEY, next); } catch (e) { /* 忽略存储不可用 */ }
      applyTheme(next);
    });
  }
  if (mql && mql.addEventListener) {
    mql.addEventListener('change', function () { if (!storedTheme()) applyTheme(systemTheme()); });
  }
  applyTheme(storedTheme() || systemTheme());

  // ---------------- 通用工具 ----------------
  function toast(msg, kind) {
    var el = $('#toast');
    el.textContent = msg;
    el.className = 'toast show ' + (kind || '');
    clearTimeout(el._timer);
    el._timer = setTimeout(function () { el.className = 'toast ' + (kind || ''); }, 2600);
  }

  // 防重复提交：点击后短暂禁用按钮，直到异步操作结束
  function guard(btn, fn) {
    if (!btn || btn.disabled) return;
    btn.disabled = true;
    var restore = function () { btn.disabled = false; };
    var p;
    try { p = fn(); } catch (e) { restore(); return; }
    Promise.resolve(p).then(restore, restore);
  }

  // 空态 / 加载态
  function emptyState(msg, loading) {
    return '<div class="empty-state">' +
      (loading ? '<span class="spinner"></span>' : '<span class="empty-ico">▤</span>') +
      '<span>' + esc(msg) + '</span></div>';
  }
  function tableState(sel, cols, msg, loading) {
    $(sel).innerHTML = '<tbody><tr><td colspan="' + cols + '">' + emptyState(msg, loading) + '</td></tr></tbody>';
  }

  // 完整设备码单元格（等宽、可换行、一键复制），绝不做截断
  function uidInner(uid, publicId) {
    var u = esc(uid || '');
    return (publicId ? '<div class="uid-public">' + esc(publicId) + '</div>' : '') +
      '<div class="uid-wrap"><code class="uid">' + (u || '—') + '</code>' +
      (u ? '<button class="copy-btn" data-copy="' + u + '" type="button">复制设备码</button>' : '') +
      '</div>';
  }

  // 一键复制：优先 navigator.clipboard，失败回退 execCommand
  function copyText(text) {
    var legacy = function () {
      var ta = document.createElement('textarea');
      ta.value = text;
      ta.setAttribute('readonly', '');
      ta.style.position = 'fixed';
      ta.style.top = '-1000px';
      ta.style.opacity = '0';
      document.body.appendChild(ta);
      ta.select();
      var ok = false;
      try { ok = document.execCommand('copy'); } catch (e) { ok = false; }
      document.body.removeChild(ta);
      return ok;
    };
    var done = function (ok) {
      if (ok === false) toast('复制失败，请手动选择设备码复制', 'err');
      else toast('已复制完整设备码', 'ok');
    };
    if (navigator.clipboard && navigator.clipboard.writeText) {
      try {
        navigator.clipboard.writeText(text).then(function () { done(true); }, function () { done(legacy()); });
      } catch (e) { done(legacy()); }
    } else {
      done(legacy());
    }
  }
  function copyUID(text) {
    if (!text) { toast('设备码为空', 'err'); return; }
    copyText(text);
  }
  // 全局事件委托：任意 [data-copy] 按钮均可复制
  document.addEventListener('click', function (e) {
    var c = e.target.closest('[data-copy]');
    if (c) copyUID(c.dataset.copy);
  });

  function showLogin(msg) {
    $('#login-overlay').classList.remove('hidden');
    $('#app').classList.add('hidden');
    $('#login-error').textContent = msg || '';
    $('#login-token').focus();
  }
  function showApp() {
    $('#login-overlay').classList.add('hidden');
    $('#app').classList.remove('hidden');
  }

  async function api(path, opts) {
    opts = opts || {};
    var headers = Object.assign({ 'Accept': 'application/json' }, opts.headers || {});
    if (token) headers['X-Admin-Token'] = token;
    var body = opts.body;
    if (body && typeof body === 'object') {
      headers['Content-Type'] = 'application/json';
      body = JSON.stringify(body);
    }
    var resp;
    try {
      resp = await fetch(path, { method: opts.method || 'GET', headers: headers, body: body, cache: 'no-store' });
    } catch (e) {
      toast('网络错误：' + e.message, 'err');
      throw e;
    }
    var data = null;
    try { data = await resp.json(); } catch (e) { data = null; }
    if (resp.status === 401) {
      showLogin('口令无效或已失效，请重新输入');
      throw new Error('unauthorized');
    }
    if (!resp.ok) {
      var msg = (data && (data.detail || data.message || data.error)) || ('请求失败 (' + resp.status + ')');
      toast(typeof msg === 'string' ? msg : ('请求失败 (' + resp.status + ')'), 'err');
      throw new Error('http_' + resp.status);
    }
    return data || {};
  }

  // ---------------- 登录 / 启动 ----------------
  $('#login-form').addEventListener('submit', async function (e) {
    e.preventDefault();
    token = $('#login-token').value.trim();
    if (!token) { $('#login-error').textContent = '请输入管理口令'; return; }
    localStorage.setItem(TOKEN_KEY, token);
    $('#login-error').textContent = '';
    try {
      await api('/beans/admin/overview');
      showApp(); startHealth(); switchPage(currentPage);
      toast('登录成功', 'ok');
    } catch (err) {
      localStorage.removeItem(TOKEN_KEY);
      token = '';
    }
  });

  $('#logout-btn').addEventListener('click', function () {
    localStorage.removeItem(TOKEN_KEY);
    token = '';
    if (healthTimer) { clearInterval(healthTimer); healthTimer = null; }
    $('#login-token').value = '';
    showLogin();
  });

  async function boot() {
    if (!token) { showLogin(); return; }
    try {
      await api('/beans/admin/overview');
      showApp(); startHealth(); switchPage('overview');
    } catch (e) { /* api 内部已展示登录框 */ }
  }

  function updateTime() {
    $('#time-pill').textContent = new Date().toLocaleString('zh-CN', { hour12: false });
  }
  async function pollHealth() {
    try {
      var r = await fetch('/beans/health', { cache: 'no-store' });
      var d = await r.json();
      var ok = d && d.ok === true && d.status === 'ok';
      $('#health-dot').className = 'dot ' + (ok ? 'on' : 'off');
      $('#health-text').textContent = ok ? '服务在线' : '服务异常';
      if (d && d.version) $('#side-version').textContent = 'v' + d.version;
    } catch (e) {
      $('#health-dot').className = 'dot off';
      $('#health-text').textContent = '服务不可达';
    }
  }
  function startHealth() {
    pollHealth(); updateTime();
    if (!healthTimer) {
      healthTimer = setInterval(pollHealth, 15000);
      setInterval(updateTime, 1000);
    }
  }

  // ---------------- 页面切换 ----------------
  var LOADERS = {};
  function switchPage(name) {
    currentPage = name;
    $$('.nav-item').forEach(function (b) { b.classList.toggle('active', b.dataset.page === name); });
    $$('.page').forEach(function (p) { p.classList.remove('active'); });
    var page = $('#page-' + name);
    if (page) page.classList.add('active');
    $('#page-title').textContent = TITLES[name] || name;
    if (LOADERS[name]) LOADERS[name]();
  }
  $('#nav').addEventListener('click', function (e) {
    var btn = e.target.closest('.nav-item');
    if (btn) switchPage(btn.dataset.page);
  });
  $$('[data-goto]').forEach(function (b) {
    b.addEventListener('click', function () { switchPage(b.dataset.goto); });
  });
  $('#refresh-btn').addEventListener('click', function () {
    if (LOADERS[currentPage]) {
      LOADERS[currentPage]();
      toast('已刷新「' + (TITLES[currentPage] || currentPage) + '」', 'ok');
    }
  });

  // ---------------- 概览 ----------------
  LOADERS.overview = async function () {
    $('#stats-grid').innerHTML = '<div class="stat glass" style="grid-column:1/-1">' + emptyState('正在加载概览数据…', true) + '</div>';
    $('#overview-status').innerHTML = emptyState('正在加载运行状态…', true);
    $('#overview-feedback').innerHTML = emptyState('正在加载最近反馈…', true);
    var d = await api('/beans/admin/overview').catch(function () { return null; });
    if (!d || d.ok === false) {
      $('#stats-grid').innerHTML = '<div class="stat glass" style="grid-column:1/-1">' + emptyState('概览数据加载失败，请刷新重试', false) + '</div>';
      $('#overview-status').innerHTML = emptyState('—', false);
      $('#overview-feedback').innerHTML = emptyState('—', false);
      return;
    }
    var s = d.stats || {};
    var devices = s.devices || 0, online = s.online || 0;
    var pct = devices > 0 ? Math.round(online / devices * 100) : 0;
    var cards = [
      { label: '设备总数', value: devices, foot: '累计注册设备', cls: 'c1' },
      { label: '在线设备', value: online, foot: '近 2 分钟有心跳', cls: 'c2' },
      { label: '在线率', value: pct + '%', foot: online + ' / ' + devices + ' 台在线', cls: 'c3', bar: pct },
      { label: '问题反馈', value: s.feedback || 0, foot: '累计工单', cls: 'c4' },
      { label: '下载授权', value: s.download_granted || 0, foot: '单独授权数', cls: 'c5' },
      { label: '回复总数', value: s.replies || 0, foot: '后台已回复', cls: 'c6' }
    ];
    $('#stats-grid').innerHTML = cards.map(function (c) {
      return '<div class="stat glass ' + c.cls + '"><div class="label">' + c.label + '</div>' +
        '<div class="value">' + esc(c.value) + '</div>' +
        (c.bar != null ? '<div class="stat-bar"><i style="width:' + Math.max(0, Math.min(100, c.bar)) + '%"></i></div>' : '') +
        '<div class="foot">' + esc(c.foot) + '</div></div>';
    }).join('');
    var ann = d.announcement || {};
    var rows = [
      ['后端版本', esc(d.version || '-')],
      ['全局下载', d.global_download_enabled ? '<span class="tag on">开启</span>' : '<span class="tag bad">关闭</span>'],
      ['公告状态', ann.enabled ? '<span class="tag on">已启用</span>' : '<span class="tag off">停用</span>'],
      ['在线率', pct + '%'],
      ['回复总数', s.replies || 0],
      ['服务器时间', esc(d.server_time || '-')]
    ];
    $('#overview-status').innerHTML = rows.map(function (r) {
      return '<div class="kv"><span class="k">' + r[0] + '</span><span class="v">' + r[1] + '</span></div>';
    }).join('');
    var gp = $('#global-pill');
    gp.textContent = '全局下载：' + (d.global_download_enabled ? '开' : '关');
    gp.className = 'pill ' + (d.global_download_enabled ? 'on' : 'off');

    var fb = await api('/beans/admin/feedback').catch(function () { return null; });
    var list = (fb && fb.feedback || []).slice(0, 4);
    $('#overview-feedback').innerHTML = list.length ? list.map(function (r) {
      return '<div class="mini-item"><div class="t">' + esc(r.submitted_at) + ' · ' +
        esc(r.public_user_id || r.user_id) + '</div>' + esc(String(r.problem || '').slice(0, 90)) + '</div>';
    }).join('') : emptyState('暂无反馈，用户提交的问题会显示在这里', false);
  };

  // ---------------- 设备 ----------------
  function renderDevices(rows) {
    if (!rows.length) {
      tableState('#devices-table', 8, '暂无设备（可调整搜索关键词或稍后刷新）', false);
      return;
    }
    var html = '<thead><tr><th>用户 / 设备码</th><th>机型 · 系统</th><th>App</th><th>最后在线</th>' +
      '<th>状态</th><th>下载</th><th>专属</th><th>操作</th></tr></thead><tbody>';
    rows.forEach(function (r) {
      var u = esc(r.user_id || '');
      var ops = '<div class="op-actions">' +
        '<button class="btn sm" data-ex-fill="' + u + '" type="button">授予专属 ID</button>' +
        '<button class="btn sm" data-dl-fill="' + u + '" type="button">授权下载</button>' +
        '<button class="btn sm ' + (r.blocked ? '' : 'danger') + '" data-block="' + u + '" data-val="' + (r.blocked ? 0 : 1) + '" type="button">' +
        (r.blocked ? '解封' : '拉黑') + '</button></div>';
      html += '<tr>' +
        '<td class="uid-cell">' + uidInner(r.user_id, r.public_user_id) + '</td>' +
        '<td>' + esc(r.device_model || r.model || '—') + '<div class="sub">' + esc((r.system_name || '') + ' ' + (r.system_version || '')) + '</div></td>' +
        '<td>' + esc(r.app_version || '—') + ' <span class="sub">(' + esc(r.app_build || '') + ')</span></td>' +
        '<td>' + esc(r.last_seen_at || '—') + '<div class="sub">' + (r.online ? '<span class="tag on">在线</span>' : '离线') + '</div></td>' +
        '<td>' + (r.blocked ? '<span class="tag bad">已拉黑</span>' : '<span class="tag off">正常</span>') + '</td>' +
        '<td>' + (r.download_unlocked ? '<span class="tag on">解锁</span>' : '<span class="tag off">锁定</span>') + '</td>' +
        '<td>' + (r.exclusive_id ? '<span class="tag vip">专属</span>' : '<span class="tag off">—</span>') + '</td>' +
        '<td class="op-cell">' + ops + '</td></tr>';
    });
    $('#devices-table').innerHTML = html + '</tbody>';
  }
  LOADERS.devices = async function () {
    tableState('#devices-table', 8, '正在加载设备列表…', true);
    var q = $('#device-search').value.trim();
    var d = await api('/beans/admin/devices?q=' + encodeURIComponent(q)).catch(function () { return null; });
    if (!d) { tableState('#devices-table', 8, '设备列表加载失败，请点击刷新重试', false); return; }
    renderDevices((d && d.devices) || []);
  };
  $('#device-search').addEventListener('input', function () {
    clearTimeout(deviceTimer);
    deviceTimer = setTimeout(LOADERS.devices, 300);
  });
  $('#device-refresh').addEventListener('click', function () { LOADERS.devices(); });
  $('#devices-table').addEventListener('click', function (e) {
    var ex = e.target.closest('[data-ex-fill]');
    if (ex) {
      $('#ex-user').value = ex.dataset.exFill;
      switchPage('exclusive');
      toast('已填入完整设备码，请在「专属 ID」页完成授予', 'ok');
      return;
    }
    var dlf = e.target.closest('[data-dl-fill]');
    if (dlf) {
      $('#dl-user').value = dlf.dataset.dlFill;
      switchPage('download');
      toast('已填入完整设备码，点击「授权下载」即可', 'ok');
      return;
    }
    var b = e.target.closest('[data-block]');
    if (!b) return;
    guard(b, async function () {
      await api('/beans/admin/device/block', {
        method: 'POST', body: { user_id: b.dataset.block, blocked: b.dataset.val === '1' }
      });
      toast('设备状态已更新', 'ok');
      await LOADERS.devices();
    });
  });

  // ---------------- 反馈 ----------------
  LOADERS.feedback = async function () {
    $('#feedback-list').innerHTML = emptyState('正在加载反馈工单…', true);
    var d = await api('/beans/admin/feedback').catch(function () { return null; });
    if (!d) { $('#feedback-list').innerHTML = emptyState('反馈加载失败，请点击刷新重试', false); return; }
    var rows = (d && d.feedback) || [];
    if (!rows.length) {
      $('#feedback-list').innerHTML = emptyState('暂无反馈工单', false);
      return;
    }
    $('#feedback-list').innerHTML = rows.map(function (r) {
      var atts = (r.attachments || []).map(function (a) {
        var url = esc(a.url || ''), name = esc(a.original_name || a.name || '附件');
        if (String(a.mime_type || '').indexOf('image/') === 0) {
          return '<div class="attach"><a href="' + url + '" target="_blank" rel="noopener"><img src="' + url + '" alt="' + name + '"></a></div>';
        }
        return '<div class="attach"><a href="' + url + '" target="_blank" rel="noopener" download>▣ ' + name + '</a></div>';
      }).join('');
      var replies = (r.replies || []).map(function (rp) {
        return '<div class="reply"><div class="rt">后台回复 · ' + esc(rp.sent_at || '') + '</div>' + esc(rp.text || '') + '</div>';
      }).join('');
      return '<div class="fb" data-id="' + esc(r.id) + '">' +
        '<div class="fb-head"><span class="fb-id">#' + esc(r.id) + '</span>' +
        '<span><button class="btn sm danger" data-del="' + esc(r.id) + '" type="button">删除工单</button></span></div>' +
        '<div class="fb-problem">' + esc(r.problem || '') + '</div>' +
        '<div class="fb-meta"><span>用户：' + esc(r.public_user_id || r.user_id || '—') + '</span>' +
        '<span>机型：' + esc(r.phone_model || '—') + '</span>' +
        '<span>系统：' + esc(r.phone_system || '—') + '</span>' +
        '<span>附件：' + (r.attachments || []).length + '</span>' +
        '<span>提交：' + esc(r.submitted_at || '') + '</span></div>' +
        (atts ? '<div class="attach-row">' + atts + '</div>' : '') + replies +
        '<div class="reply-form"><input placeholder="输入回复内容…">' +
        '<button class="btn sm primary" data-reply="' + esc(r.id) + '" type="button">发送回复</button></div></div>';
    }).join('');
  };
  $('#feedback-refresh').addEventListener('click', function () { LOADERS.feedback(); });
  $('#feedback-list').addEventListener('click', function (e) {
    var del = e.target.closest('[data-del]');
    if (del) {
      if (!confirm('确认删除这条反馈工单？此操作不可恢复。')) return;
      guard(del, async function () {
        await api('/beans/admin/feedback/' + encodeURIComponent(del.dataset.del), { method: 'DELETE' });
        toast('工单已删除', 'ok');
        await LOADERS.feedback();
      });
      return;
    }
    var rep = e.target.closest('[data-reply]');
    if (rep) {
      var card = rep.closest('.fb');
      var input = card.querySelector('input');
      var text = input.value.trim();
      if (!text) { toast('请输入回复内容', 'err'); return; }
      guard(rep, async function () {
        var res = await api('/beans/admin/feedback/' + encodeURIComponent(rep.dataset.reply) + '/reply',
          { method: 'POST', body: { text: text } });
        if (res && res.ok) { toast('回复已发送', 'ok'); await LOADERS.feedback(); }
      });
    }
  });

  // ---------------- 公告 ----------------
  function updateAnnCount() {
    var n = $('#ann-text').value.length;
    var el = $('#ann-count');
    if (el) { el.textContent = n + ' / 8000'; el.classList.toggle('over', n >= 8000); }
  }
  function renderPreview() {
    var on = $('#ann-enabled').checked;
    var t = $('#ann-text').value;
    var box = $('#ann-preview');
    box.className = 'ann-preview' + (on ? '' : ' off');
    var body = t.trim() ? esc(t) : '<span class="empty">（暂无公告内容，保存并启用后将在此展示）</span>';
    box.innerHTML =
      '<div class="ann-card"><div class="ann-card-head"><span class="ann-badge">公告</span>' +
      '<span class="ann-card-title">系统公告</span></div>' +
      '<div class="ann-card-body">' + body + '</div></div>' +
      (on ? '' : '<div class="ann-off-note">公告当前未启用，App 内不会展示</div>');
    updateAnnCount();
  }
  LOADERS.announcement = async function () {
    $('#ann-preview').innerHTML = emptyState('正在加载公告…', true);
    var d = await api('/beans/admin/announcement').catch(function () { return null; });
    if (!d) { $('#ann-preview').innerHTML = emptyState('公告加载失败，请刷新重试', false); return; }
    $('#ann-enabled').checked = !!d.enabled;
    $('#ann-text').value = d.text || '';
    $('#ann-updated').textContent = d.updated_at ? ('更新于 ' + d.updated_at) : '';
    renderPreview();
  };
  $('#ann-enabled').addEventListener('change', renderPreview);
  $('#ann-text').addEventListener('input', renderPreview);
  $('#ann-save').addEventListener('click', function () {
    guard($('#ann-save'), async function () {
      var res = await api('/beans/admin/announcement', {
        method: 'POST', body: { enabled: $('#ann-enabled').checked, text: $('#ann-text').value }
      });
      if (res && res.ok) {
        $('#ann-updated').textContent = '更新于 ' + (res.updated_at || '');
        toast('公告已保存', 'ok');
      }
    });
  });

  // ---------------- 下载授权 ----------------
  LOADERS.download = async function () {
    tableState('#dl-table', 5, '正在加载授权记录…', true);
    var d = await api('/beans/admin/download').catch(function () { return null; });
    if (!d) { tableState('#dl-table', 5, '授权记录加载失败，请刷新重试', false); return; }
    $('#dl-global').checked = !!d.global_enabled;
    var rows = d.records || [];
    if (!rows.length) {
      tableState('#dl-table', 5, '暂无单独授权记录（可开启全局放行，或在上方单独授权）', false);
      return;
    }
    var html = '<thead><tr><th>用户 / 设备码</th><th>机型</th><th>状态</th><th>变更时间</th><th>操作</th></tr></thead><tbody>';
    rows.forEach(function (r) {
      var u = esc(r.user_id || '');
      html += '<tr>' +
        '<td class="uid-cell">' + uidInner(r.user_id, r.public_user_id) + '</td>' +
        '<td>' + esc(r.device_model || '—') + '</td>' +
        '<td>' + (r.enabled ? '<span class="tag on">已授权</span>' : '<span class="tag bad">已锁定</span>') + '</td>' +
        '<td>' + esc(r.changed_at || '—') + '</td>' +
        '<td class="op-cell"><div class="op-actions"><button class="btn sm" data-dl="' + u + '" data-val="' + (r.enabled ? 0 : 1) + '" type="button">' +
        (r.enabled ? '取消授权' : '授权') + '</button></div></td></tr>';
    });
    $('#dl-table').innerHTML = html + '</tbody>';
  };
  $('#dl-global').addEventListener('change', function (e) {
    var sw = e.target;
    guard(sw, async function () {
      await api('/beans/admin/download/global', { method: 'POST', body: { enabled: sw.checked } });
      toast('全局开关已更新', 'ok');
    });
  });
  async function grantDownload(enabled) {
    var uid = $('#dl-user').value.trim();
    if (!uid) { toast('请输入设备码', 'err'); return; }
    await api('/beans/admin/download/grant', { method: 'POST', body: { user_id: uid, enabled: enabled } });
    toast(enabled ? '已授权下载' : '已取消授权', 'ok');
    $('#dl-user').value = '';
    await LOADERS.download();
  }
  $('#dl-grant').addEventListener('click', function () { guard($('#dl-grant'), function () { return grantDownload(true); }); });
  $('#dl-revoke').addEventListener('click', function () { guard($('#dl-revoke'), function () { return grantDownload(false); }); });
  $('#dl-table').addEventListener('click', function (e) {
    var b = e.target.closest('[data-dl]');
    if (!b) return;
    guard(b, async function () {
      await api('/beans/admin/download/grant', {
        method: 'POST', body: { user_id: b.dataset.dl, enabled: b.dataset.val === '1' }
      });
      toast('授权已更新', 'ok');
      await LOADERS.download();
    });
  });

  // ---------------- 专属 ID ----------------
  LOADERS.exclusive = async function () {
    tableState('#ex-table', 5, '正在加载专属 ID 记录…', true);
    var d = await api('/beans/admin/exclusive').catch(function () { return null; });
    if (!d) { tableState('#ex-table', 5, '专属 ID 记录加载失败，请刷新重试', false); return; }
    var rows = (d && d.records) || [];
    if (!rows.length) {
      tableState('#ex-table', 5, '暂无专属 ID 记录', false);
      return;
    }
    var html = '<thead><tr><th>用户 / 设备码</th><th>专属 ID</th><th>样式</th><th>状态</th><th>变更时间</th></tr></thead><tbody>';
    rows.forEach(function (r) {
      var style = r.exclusive_badge_style === 'classic_gold' ? '经典金色' : '黑紫金';
      html += '<tr>' +
        '<td class="uid-cell">' + uidInner(r.user_id, r.public_user_id) + '</td>' +
        '<td>' + esc(r.public_user_id || '—') + '</td><td>' + style + '</td>' +
        '<td>' + (r.enabled ? '<span class="tag vip">已启用</span>' : '<span class="tag off">停用</span>') + '</td>' +
        '<td>' + esc(r.changed_at || '—') + '</td></tr>';
    });
    $('#ex-table').innerHTML = html + '</tbody>';
  };
  async function grantExclusive(enabled) {
    var uid = $('#ex-user').value.trim();
    if (!uid) { toast('请输入设备码', 'err'); return; }
    var res = await api('/beans/admin/exclusive/grant', {
      method: 'POST',
      body: {
        user_id: uid,
        assigned_public_user_id: $('#ex-public').value.trim(),
        badge_style: $('#ex-style').value,
        enabled: enabled
      }
    });
    if (res && res.ok) { toast('专属 ID 已更新', 'ok'); await LOADERS.exclusive(); }
  }
  $('#ex-grant').addEventListener('click', function () { guard($('#ex-grant'), function () { return grantExclusive(true); }); });
  $('#ex-revoke').addEventListener('click', function () { guard($('#ex-revoke'), function () { return grantExclusive(false); }); });

  // ---------------- 汽水配置 ----------------
  LOADERS.qishui = async function () {
    var box = $('#qs-result');
    box.className = 'result-box';
    box.textContent = '正在读取配置…';
    var d = await api('/beans/admin/qishui/config').catch(function () { return null; });
    if (!d) { box.className = 'result-box err'; box.textContent = '配置读取失败，请刷新重试'; return; }
    var c = d.config || {};
    $('#qs-cookie').value = c.QISHUI_COOKIE || '';
    $('#qs-helios').value = c.QISHUI_X_HELIOS || '';
    $('#qs-medusa').value = c.QISHUI_X_MEDUSA || '';
    $('#qs-device').value = c.QISHUI_DEVICE_ID || '';
    $('#qs-install').value = c.QISHUI_INSTALL_ID || '';
    box.className = 'result-box';
    box.textContent = '配置来源：' + (d.source === 'runtime' ? 'data/config.json（运行时）' : '环境变量') +
      ' · ' + (d.configured ? '已配置凭证' : '未配置凭证（解析接口会返回空结果）');
  };
  $('#qs-save').addEventListener('click', function () {
    guard($('#qs-save'), async function () {
      var res = await api('/beans/admin/qishui/config', {
        method: 'POST',
        body: {
          QISHUI_COOKIE: $('#qs-cookie').value,
          QISHUI_X_HELIOS: $('#qs-helios').value,
          QISHUI_X_MEDUSA: $('#qs-medusa').value,
          QISHUI_DEVICE_ID: $('#qs-device').value,
          QISHUI_INSTALL_ID: $('#qs-install').value
        }
      });
      if (res && res.ok) { toast('配置已保存并即时生效', 'ok'); await LOADERS.qishui(); }
    });
  });
  $('#qs-test').addEventListener('click', function () {
    guard($('#qs-test'), async function () {
      var box = $('#qs-result');
      box.className = 'result-box';
      box.textContent = '正在测试…';
      var lines = [];
      try {
        var r1 = await fetch('/qishui/health', { cache: 'no-store' });
        var d1 = await r1.json();
        lines.push('[/qishui/health] ' + (d1.code === 0 ? 'OK · ' + JSON.stringify(d1.data) : '异常'));
      } catch (e) { lines.push('[/qishui/health] 失败：' + e.message); }
      try {
        var r2 = await fetch('/qishui/search/mixed?keywords=' + encodeURIComponent('周杰伦') + '&count=5', { cache: 'no-store' });
        var d2 = await r2.json();
        var tracks = (d2.data && d2.data.tracks) || [];
        lines.push('[/qishui/search/mixed] code=' + d2.code + ' · tracks=' + tracks.length +
          (d2.data && d2.data.upstream ? ' · ' + JSON.stringify(d2.data.upstream) : ''));
        if (tracks.length) {
          lines.push('示例：' + tracks.slice(0, 3).map(function (t) {
            return (t.name || '') + ' / ' + (t.artists_text || '');
          }).join(' | '));
        } else {
          lines.push('未拿到曲目（上游不可用或凭证缺失时返回空结果，属正常降级，不抛错）');
        }
      } catch (e) { lines.push('[/qishui/search/mixed] 失败：' + e.message); }
      box.textContent = lines.join('\n');
      box.className = 'result-box ' + (lines[0].indexOf('OK') >= 0 ? 'ok' : '');
    });
  });

  // ---------------- 接口自检 ----------------
  LOADERS.diagnostics = async function () {
    $('#diag-info').innerHTML = emptyState('正在读取服务端诊断…', true);
    $('#diag-endpoints').innerHTML = emptyState('正在枚举接口…', true);
    var d = await api('/beans/admin/diagnostics').catch(function () { return null; });
    if (!d) {
      $('#diag-info').innerHTML = emptyState('诊断信息获取失败，请重新检测', false);
      $('#diag-endpoints').innerHTML = emptyState('—', false);
      return;
    }
    var t = d.tables || {};
    var rows = [
      ['后端版本', esc(d.version || '-')],
      ['数据库', d.db_ok ? '<span class="tag on">正常</span>' : '<span class="tag bad">异常</span>'],
      ['设备 / 反馈 / 授权 / 回复', (t.devices || 0) + ' / ' + (t.feedback || 0) + ' / ' + (t.download_access || 0) + ' / ' + (t.replies || 0)],
      ['汽水凭证', d.qishui_configured ? '<span class="tag on">已配置</span>' : '<span class="tag off">未配置</span>'],
      ['解密接口', d.qishui_decrypt_enabled ? '启用' : '停用'],
      ['上游超时', (d.qishui_timeout_ms || 0) + ' ms'],
      ['管理口令', d.admin_token_is_default ? '<span class="tag bad">使用默认值，请修改</span>' : '<span class="tag on">已自定义</span>'],
      ['运行时间', (d.uptime_seconds || 0) + ' 秒']
    ];
    $('#diag-info').innerHTML = rows.map(function (r) {
      return '<div class="kv"><span class="k">' + r[0] + '</span><span class="v">' + r[1] + '</span></div>';
    }).join('');

    var eps = d.endpoints || [];
    var container = $('#diag-endpoints');
    if (!eps.length) { container.innerHTML = emptyState('暂无接口清单', false); return; }
    container.innerHTML = eps.map(function (e, i) {
      return '<div class="diag-item" id="diag-' + i + '"><span class="name">' + esc(e.label) +
        '</span><span class="path">' + esc(e.path) + '</span><span class="state">检测中…</span></div>';
    }).join('');
    eps.forEach(async function (e, i) {
      var el = $('#diag-' + i);
      if (!el) return;
      var t0 = performance.now();
      try {
        var headers = {};
        if (e.protected && token) headers['X-Admin-Token'] = token;
        var r = await fetch(encodeURI(e.path), { headers: headers, cache: 'no-store' });
        var ok = r.ok;
        try {
          var j = await r.json();
          if (j.code !== undefined) ok = ok && j.code === 0;
          else if (j.ok !== undefined) ok = ok && j.ok === true;
        } catch (_) { /* 非 JSON 也按 HTTP 状态判定 */ }
        var ms = Math.round(performance.now() - t0);
        el.querySelector('.state').innerHTML = '<span class="tag ' + (ok ? 'on' : 'bad') + '">' +
          (ok ? '正常' : '异常') + ' · ' + ms + 'ms</span>';
      } catch (err) {
        el.querySelector('.state').innerHTML = '<span class="tag bad">不可达</span>';
      }
    });
  };
  $('#diag-refresh').addEventListener('click', function () { LOADERS.diagnostics(); });

  boot();
})();
