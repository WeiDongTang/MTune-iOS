/* MTune 控制台 · 原生 JS，无外部依赖、无构建工具、离线可用 */
(function () {
  'use strict';

  var TOKEN_KEY = 'mtune_admin_token';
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
  var short = function (s) {
    s = String(s || '');
    return s.length > 20 ? s.slice(0, 9) + '…' + s.slice(-7) : s;
  };

  var TITLES = {
    overview: '概览', devices: '设备', feedback: '问题反馈',
    announcement: '公告编辑', download: '下载授权', exclusive: '专属 ID 管理',
    qishui: '汽水音乐配置', diagnostics: '接口自检'
  };

  function toast(msg, kind) {
    var el = $('#toast');
    el.textContent = msg;
    el.className = 'toast show ' + (kind || '');
    clearTimeout(el._timer);
    el._timer = setTimeout(function () { el.className = 'toast ' + (kind || ''); }, 2600);
  }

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
      toast('请求失败 (' + resp.status + ')', 'err');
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

  // ---------------- 概览 ----------------
  LOADERS.overview = async function () {
    var d = await api('/beans/admin/overview').catch(function () { return null; });
    if (!d || !d.ok) return;
    var s = d.stats || {};
    var cards = [
      ['设备总数', s.devices || 0, '累计注册设备', 'c1'],
      ['在线设备', s.online || 0, '近 2 分钟有心跳', 'c2'],
      ['问题反馈', s.feedback || 0, '累计工单', 'c3'],
      ['下载授权', s.download_granted || 0, '单独授权数', 'c4']
    ];
    $('#stats-grid').innerHTML = cards.map(function (c) {
      return '<div class="stat glass ' + c[3] + '"><span class="glow"></span><div class="label">' + c[0] +
        '</div><div class="value">' + c[1] + '</div><div class="foot">' + c[2] + '</div></div>';
    }).join('');
    var ann = d.announcement || {};
    var rows = [
      ['后端版本', esc(d.version || '-')],
      ['全局下载', d.global_download_enabled ? '<span class="tag on">开启</span>' : '<span class="tag bad">关闭</span>'],
      ['公告状态', ann.enabled ? '<span class="tag on">已启用</span>' : '<span class="tag off">停用</span>'],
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
    }).join('') : '<div class="mini-item"><div class="t">暂无反馈</div><span class="muted">用户提交的问题会显示在这里</span></div>';
  };

  // ---------------- 设备 ----------------
  function renderDevices(rows) {
    if (!rows.length) {
      $('#devices-table').innerHTML = '<thead><tr><th>设备</th></tr></thead><tbody><tr><td class="empty-row">暂无设备</td></tr></tbody>';
      return;
    }
    var html = '<thead><tr><th>用户 / 设备码</th><th>机型 · 系统</th><th>App</th><th>最后在线</th>' +
      '<th>状态</th><th>下载</th><th>专属</th><th>操作</th></tr></thead><tbody>';
    rows.forEach(function (r) {
      html += '<tr>' +
        '<td><div>' + esc(r.public_user_id || '—') + '</div><div class="sub">' + esc(short(r.user_id)) + '</div></td>' +
        '<td>' + esc(r.device_model || r.model || '—') + '<div class="sub">' + esc((r.system_name || '') + ' ' + (r.system_version || '')) + '</div></td>' +
        '<td>' + esc(r.app_version || '—') + ' <span class="sub">(' + esc(r.app_build || '') + ')</span></td>' +
        '<td>' + esc(r.last_seen_at || '—') + '<div class="sub">' + (r.online ? '<span class="tag on">在线</span>' : '离线') + '</div></td>' +
        '<td>' + (r.blocked ? '<span class="tag bad">已拉黑</span>' : '<span class="tag off">正常</span>') + '</td>' +
        '<td>' + (r.download_unlocked ? '<span class="tag on">解锁</span>' : '<span class="tag off">锁定</span>') + '</td>' +
        '<td>' + (r.exclusive_id ? '<span class="tag vip">专属</span>' : '<span class="tag off">—</span>') + '</td>' +
        '<td><button class="btn sm" data-block="' + esc(r.user_id) + '" data-val="' + (r.blocked ? 0 : 1) + '">' +
        (r.blocked ? '解封' : '拉黑') + '</button></td></tr>';
    });
    $('#devices-table').innerHTML = html + '</tbody>';
  }
  LOADERS.devices = async function () {
    var q = $('#device-search').value.trim();
    var d = await api('/beans/admin/devices?q=' + encodeURIComponent(q)).catch(function () { return null; });
    renderDevices((d && d.devices) || []);
  };
  $('#device-search').addEventListener('input', function () {
    clearTimeout(deviceTimer);
    deviceTimer = setTimeout(LOADERS.devices, 300);
  });
  $('#device-refresh').addEventListener('click', function () { LOADERS.devices(); });
  $('#devices-table').addEventListener('click', async function (e) {
    var b = e.target.closest('[data-block]');
    if (!b) return;
    await api('/beans/admin/device/block', {
      method: 'POST', body: { user_id: b.dataset.block, blocked: b.dataset.val === '1' }
    });
    toast('设备状态已更新', 'ok');
    LOADERS.devices();
  });

  // ---------------- 反馈 ----------------
  LOADERS.feedback = async function () {
    var d = await api('/beans/admin/feedback').catch(function () { return null; });
    var rows = (d && d.feedback) || [];
    if (!rows.length) {
      $('#feedback-list').innerHTML = '<div class="empty-row">暂无反馈工单</div>';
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
        '<span><button class="btn sm danger" data-del="' + esc(r.id) + '">删除工单</button></span></div>' +
        '<div class="fb-problem">' + esc(r.problem || '') + '</div>' +
        '<div class="fb-meta"><span>用户：' + esc(r.public_user_id || r.user_id || '—') + '</span>' +
        '<span>机型：' + esc(r.phone_model || '—') + '</span>' +
        '<span>系统：' + esc(r.phone_system || '—') + '</span>' +
        '<span>附件：' + (r.attachments || []).length + '</span>' +
        '<span>提交：' + esc(r.submitted_at || '') + '</span></div>' +
        (atts ? '<div class="attach-row">' + atts + '</div>' : '') + replies +
        '<div class="reply-form"><input placeholder="输入回复内容…">' +
        '<button class="btn sm primary" data-reply="' + esc(r.id) + '">发送回复</button></div></div>';
    }).join('');
  };
  $('#feedback-refresh').addEventListener('click', function () { LOADERS.feedback(); });
  $('#feedback-list').addEventListener('click', async function (e) {
    var del = e.target.closest('[data-del]');
    if (del) {
      if (!confirm('确认删除这条反馈工单？此操作不可恢复。')) return;
      await api('/beans/admin/feedback/' + encodeURIComponent(del.dataset.del), { method: 'DELETE' });
      toast('工单已删除', 'ok');
      LOADERS.feedback();
      return;
    }
    var rep = e.target.closest('[data-reply]');
    if (rep) {
      var card = rep.closest('.fb');
      var input = card.querySelector('input');
      var text = input.value.trim();
      if (!text) { toast('请输入回复内容', 'err'); return; }
      var res = await api('/beans/admin/feedback/' + encodeURIComponent(rep.dataset.reply) + '/reply',
        { method: 'POST', body: { text: text } });
      if (res && res.ok) { toast('回复已发送', 'ok'); LOADERS.feedback(); }
    }
  });

  // ---------------- 公告 ----------------
  function renderPreview() {
    var on = $('#ann-enabled').checked;
    var t = $('#ann-text').value.trim();
    $('#ann-preview').className = 'ann-preview' + (on ? '' : ' off');
    $('#ann-preview').innerHTML = t ? esc(t) : '<span class="empty">（启用后可在此预览公告内容）</span>';
  }
  LOADERS.announcement = async function () {
    var d = await api('/beans/admin/announcement').catch(function () { return null; });
    if (!d) return;
    $('#ann-enabled').checked = !!d.enabled;
    $('#ann-text').value = d.text || '';
    $('#ann-updated').textContent = d.updated_at ? ('更新于 ' + d.updated_at) : '';
    renderPreview();
  };
  $('#ann-enabled').addEventListener('change', renderPreview);
  $('#ann-text').addEventListener('input', renderPreview);
  $('#ann-save').addEventListener('click', async function () {
    var res = await api('/beans/admin/announcement', {
      method: 'POST', body: { enabled: $('#ann-enabled').checked, text: $('#ann-text').value }
    });
    if (res && res.ok) {
      $('#ann-updated').textContent = '更新于 ' + (res.updated_at || '');
      toast('公告已保存', 'ok');
    }
  });

  // ---------------- 下载授权 ----------------
  LOADERS.download = async function () {
    var d = await api('/beans/admin/download').catch(function () { return null; });
    if (!d) return;
    $('#dl-global').checked = !!d.global_enabled;
    var rows = d.records || [];
    if (!rows.length) {
      $('#dl-table').innerHTML = '<thead><tr><th>设备</th></tr></thead><tbody><tr><td class="empty-row">暂无单独授权记录</td></tr></tbody>';
      return;
    }
    var html = '<thead><tr><th>用户 / 设备码</th><th>机型</th><th>状态</th><th>变更时间</th><th>操作</th></tr></thead><tbody>';
    rows.forEach(function (r) {
      html += '<tr><td>' + esc(r.public_user_id || '—') + '<div class="sub">' + esc(short(r.user_id)) + '</div></td>' +
        '<td>' + esc(r.device_model || '—') + '</td>' +
        '<td>' + (r.enabled ? '<span class="tag on">已授权</span>' : '<span class="tag bad">已锁定</span>') + '</td>' +
        '<td>' + esc(r.changed_at || '—') + '</td>' +
        '<td><button class="btn sm" data-dl="' + esc(r.user_id) + '" data-val="' + (r.enabled ? 0 : 1) + '">' +
        (r.enabled ? '取消' : '授权') + '</button></td></tr>';
    });
    $('#dl-table').innerHTML = html + '</tbody>';
  };
  $('#dl-global').addEventListener('change', async function (e) {
    await api('/beans/admin/download/global', { method: 'POST', body: { enabled: e.target.checked } });
    toast('全局开关已更新', 'ok');
  });
  async function grantDownload(enabled) {
    var uid = $('#dl-user').value.trim();
    if (!uid) { toast('请输入设备码', 'err'); return; }
    await api('/beans/admin/download/grant', { method: 'POST', body: { user_id: uid, enabled: enabled } });
    toast(enabled ? '已授权下载' : '已取消授权', 'ok');
    $('#dl-user').value = '';
    LOADERS.download();
  }
  $('#dl-grant').addEventListener('click', function () { grantDownload(true); });
  $('#dl-revoke').addEventListener('click', function () { grantDownload(false); });
  $('#dl-table').addEventListener('click', async function (e) {
    var b = e.target.closest('[data-dl]');
    if (!b) return;
    await api('/beans/admin/download/grant', {
      method: 'POST', body: { user_id: b.dataset.dl, enabled: b.dataset.val === '1' }
    });
    toast('授权已更新', 'ok');
    LOADERS.download();
  });

  // ---------------- 专属 ID ----------------
  LOADERS.exclusive = async function () {
    var d = await api('/beans/admin/exclusive').catch(function () { return null; });
    var rows = (d && d.records) || [];
    if (!rows.length) {
      $('#ex-table').innerHTML = '<thead><tr><th>设备</th></tr></thead><tbody><tr><td class="empty-row">暂无专属 ID 记录</td></tr></tbody>';
      return;
    }
    var html = '<thead><tr><th>用户 / 设备码</th><th>专属 ID</th><th>样式</th><th>状态</th><th>变更时间</th></tr></thead><tbody>';
    rows.forEach(function (r) {
      var style = r.exclusive_badge_style === 'classic_gold' ? '经典金色' : '黑紫金';
      html += '<tr><td>' + esc(r.public_user_id || '—') + '<div class="sub">' + esc(short(r.user_id)) + '</div></td>' +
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
    if (res && res.ok) { toast('专属 ID 已更新', 'ok'); LOADERS.exclusive(); }
  }
  $('#ex-grant').addEventListener('click', function () { grantExclusive(true); });
  $('#ex-revoke').addEventListener('click', function () { grantExclusive(false); });

  // ---------------- 汽水配置 ----------------
  LOADERS.qishui = async function () {
    var d = await api('/beans/admin/qishui/config').catch(function () { return null; });
    if (!d) return;
    var c = d.config || {};
    $('#qs-cookie').value = c.QISHUI_COOKIE || '';
    $('#qs-helios').value = c.QISHUI_X_HELIOS || '';
    $('#qs-medusa').value = c.QISHUI_X_MEDUSA || '';
    $('#qs-device').value = c.QISHUI_DEVICE_ID || '';
    $('#qs-install').value = c.QISHUI_INSTALL_ID || '';
    var box = $('#qs-result');
    box.className = 'result-box';
    box.textContent = '配置来源：' + (d.source === 'runtime' ? 'data/config.json（运行时）' : '环境变量') +
      ' · ' + (d.configured ? '已配置凭证' : '未配置凭证（解析接口会返回空结果）');
  };
  $('#qs-save').addEventListener('click', async function () {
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
    if (res && res.ok) { toast('配置已保存并即时生效', 'ok'); LOADERS.qishui(); }
  });
  $('#qs-test').addEventListener('click', async function () {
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

  // ---------------- 接口自检 ----------------
  LOADERS.diagnostics = async function () {
    var d = await api('/beans/admin/diagnostics').catch(function () { return null; });
    if (!d) {
      $('#diag-info').innerHTML = '<div class="kv"><span class="k">诊断</span><span class="v">无法获取</span></div>';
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
