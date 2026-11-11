/**
 * NasTune · LX 音源脚本协议示例（仅作格式说明，不进 App bundle、不含任何真实密钥）
 *
 * 合规：脚本必须由用户在设置页「运行时导入」或随二进制打包，
 *       绝不由 App 在线下载执行（App Store Guideline 2.5.2）。
 *
 * App 自研 JSC 运行时（NasTune/Sources/LX/LXRuntime.swift）提供的 globalThis.lx：
 *   lx.version / lx.env / lx.currentScriptInfo
 *   lx.on(event, handler)          注册事件；本例只实现 musicUrl
 *   lx.send(event, payload)        向宿主回报事件
 *   lx.request(url, options, cb)   带 X-API-Key 的网络出口，cb(error, text, response)
 *   lx.utils.str2base64 / base642str
 *
 * musicUrl 调用约定：handler({ source, songId, quality }, callback)
 *   · 回调式：callback(urlString)
 *   · 也可直接 return urlString（运行时两种都兼容）
 * quality 可取：128k / 320k / flac / flac24bit / hires / atmos / atmos_plus / master
 */

(function () {
  'use strict';

  // 只用占位域名，避免示例被误当成真实音源
  var ENDPOINT = 'https://example.invalid/api/music/url';

  lx.on('musicUrl', function (info, callback) {
    var qs = '?source=' + encodeURIComponent(info.source)
           + '&songId=' + encodeURIComponent(info.songId)
           + '&quality=' + encodeURIComponent(info.quality || 'flac');

    lx.request(ENDPOINT + qs, { method: 'GET' }, function (err, text) {
      if (err) {
        lx.send('musicUrl:error', { message: String(err) });
        callback('');
        return;
      }
      try {
        var parsed = JSON.parse(text);
        var url = parsed && (parsed.url || parsed.data && parsed.data.url);
        callback(url || '');
      } catch (e) {
        callback('');
      }
    });
  });

  lx.send('script:ready', { name: 'NasTune example', actions: ['musicUrl'] });
})();
