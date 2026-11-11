#if !NASTUNE_APPSTORE

import Foundation
import CryptoKit
@preconcurrency import Dispatch
@preconcurrency import JavaScriptCore

// MARK: - LX 自定义音源脚本运行时（v2.3 · 对齐 LX Music 官方协议）
/// 之前版本造了一套自创的 `lx.on("musicUrl", handler)` 回调协议，与真实音源脚本不兼容：
/// 真实脚本（如「聆澜音源」）按官方文档使用
///   const { EVENT_NAMES, request, on, send, env, version } = globalThis.lx
///   on(EVENT_NAMES.request, ({action, source, info}) => Promise)
///   send(EVENT_NAMES.inited, { sources })
///   request(url, options, (err, resp, body) => ...)
/// 且大量调用 console.log。缺少 EVENT_NAMES / console 会让脚本在初始化阶段直接抛异常，
/// 表现为「导入了音源却既不能播放也不能搜索」。本实现完整补齐宿主环境。
///
/// 合规：仅 Sideload 变体编译；App Store 变体由 NASTUNE_APPSTORE 编译条件整块移除。
/// 并发契约：JSContext/JSValue 非 Sendable，全部经 @unchecked Sendable 盒子承载，
///          且只在私有串行队列 `queue` 上访问；网络回调先回到该队列再触碰 JS 对象。
final class LXRuntime: @unchecked Sendable {

    struct Resolved {
        let url: URL
        let headers: [String: String]
        let sourceName: String
    }

    /// 单个脚本一次换链的原始结果（URL + 脚本声明的防盗链头）
    private struct RawLink {
        let url: URL
        let headers: [String: String]
    }

    enum RuntimeError: LocalizedError {
        case contextUnavailable
        case scriptFailed(String)
        case noRequestHandler
        case timeout
        case noEnabledScript
        case sourceNotSupported(String)

        var errorDescription: String? {
            switch self {
            case .contextUnavailable:      return "JS 运行时不可用"
            case .scriptFailed(let m):     return "音源脚本异常：\(m)"
            case .noRequestHandler:        return "音源未注册 request 事件（不是有效的 LX 自定义源脚本）"
            case .timeout:                 return "音源解析超时"
            case .noEnabledScript:         return "尚未导入或启用任何自定义音源"
            case .sourceNotSupported(let s): return "没有已启用音源支持平台 \(s)"
            }
        }
    }

    /// 装载完成的脚本盒子：每个源一个独立 JSContext，互不污染全局 lx
    private final class ScriptBox: @unchecked Sendable {
        let context: JSContext
        let name: String
        let id: String
        /// inited 事件里声明的 sources，空表示脚本未声明（旧式脚本，不做过滤）
        let supportedSources: Set<String>
        let qualitys: [String: [String]]

        init(context: JSContext, name: String, id: String,
             supportedSources: Set<String>, qualitys: [String: [String]]) {
            self.context = context
            self.name = name
            self.id = id
            self.supportedSources = supportedSources
            self.qualitys = qualitys
        }
    }

    /// 装载期临时状态：脚本通过 on/send 注册进来的 handler 与能力声明
    private final class LoaderState: @unchecked Sendable {
        let lock = NSLock()
        var requestHandler: JSValue?
        var legacyHandler: JSValue?
        var sources: [String: [String]] = [:]
        var timers: [String: DispatchWorkItem] = [:]
    }

    /// 跨线程承载 JSValue（URLSession / 定时器回调必须回到串行队列后再使用）
    private final class JSValueBox: @unchecked Sendable {
        let value: JSValue?
        init(_ value: JSValue?) { self.value = value }
    }

    /// DispatchWorkItem 非 Sendable，用盒子承载以便在 @Sendable 闭包里取消超时任务
    private final class TimeoutBox: @unchecked Sendable {
        let item: DispatchWorkItem
        init(_ item: DispatchWorkItem) { self.item = item }
    }

    /// 保证 CheckedContinuation 只被 resume 一次（成功 / 失败 / 超时三者竞争）
    private final class CompletionGuard: @unchecked Sendable {
        private let lock = NSLock()
        private var finished = false
        private let body: (Result<RawLink, Error>) -> Void
        init(_ body: @escaping (Result<RawLink, Error>) -> Void) { self.body = body }
        func finish(_ result: Result<RawLink, Error>) {
            lock.lock()
            guard !finished else { lock.unlock(); return }
            finished = true
            lock.unlock()
            body(result)
        }
    }

    private var boxes: [ScriptBox] = []
    private var autoSwitch: Bool = true
    private var loadErrors: [String] = []
    private let queue = DispatchQueue(label: "cn.nastune.lxruntime", qos: .userInitiated)

    init() {}

    // MARK: - 装载
    /// 重新装载全部已启用脚本（导入 / 启用 / 删除 / 刷新后由 UI 层触发）
    func reload(scripts: [(id: String, name: String, script: String)], autoSwitch: Bool) {
        // JSC 的 Promise microtask 依赖宿主 runloop 驱动：若 JS 跑在无 runloop 的
        // 后台 GCD 队列上，.then 回调可能永不执行（表现为解析超时）。因此把
        // 所有 JSContext/JSValue 操作统一放到主线程，纯 Swift 状态仍由串行队列保护。
        let build = { () -> ([ScriptBox], [String]) in
            var newBoxes: [ScriptBox] = []
            var errors: [String] = []

            for item in scripts {
                guard let ctx = JSContext() else {
                    errors.append("\(item.name)：无法创建 JS 运行环境")
                    continue
                }
                let state = LoaderState()
                self.installHostAPIs(on: ctx, state: state, name: item.name)
                // 清掉宿主环境注入脚本可能留下的异常，避免误判为音源脚本初始化失败
                ctx.exception = nil
                ctx.evaluateScript(item.script)

                if let ex = ctx.exception {
                    errors.append("\(item.name)：\(ex.toString() ?? "脚本初始化异常")")
                    continue
                }

                // 把脚本注册的 handler 暴露给 __lxInvoke 包装函数
                if let handler = state.requestHandler {
                    ctx.setObject(handler, forKeyedSubscript: "__lxRequestHandler" as NSString)
                }
                if let handler = state.legacyHandler {
                    ctx.setObject(handler, forKeyedSubscript: "__lxMusicUrlHandler" as NSString)
                }
                if state.requestHandler == nil && state.legacyHandler == nil {
                    errors.append("\(item.name)：未注册 request / musicUrl 事件，可能不是音源脚本")
                    continue
                }

                newBoxes.append(ScriptBox(context: ctx, name: item.name, id: item.id,
                                          supportedSources: Set(state.sources.keys),
                                          qualitys: state.sources))
            }
            return (newBoxes, errors)
        }

        let result: ([ScriptBox], [String]) = Thread.isMainThread
            ? build()
            : DispatchQueue.main.sync { build() }
        queue.sync {
            self.autoSwitch = autoSwitch
            self.boxes = result.0
            self.loadErrors = result.1
        }
    }

    /// 单脚本兼容入口（旧调用点 / 测试替身）
    func load(script: String) throws {
        reload(scripts: [("single", "自定义音源", script)], autoSwitch: true)
        if let first = loadDiagnostics.first { throw RuntimeError.scriptFailed(first) }
        if !hasLoadedScripts { throw RuntimeError.noRequestHandler }
    }

    var loadedSourceNames: [String] { queue.sync { boxes.map { $0.name } } }
    var hasLoadedScripts: Bool { queue.sync { !boxes.isEmpty } }
    /// 供「自定义源管理」页展示装载失败原因，避免只显示「0 个脚本」却无从排查
    var loadDiagnostics: [String] { queue.sync { loadErrors } }
    /// 已声明的音质能力（按 source），供 UI 展示
    var declaredQualitys: [String: [String]] {
        queue.sync {
            var out: [String: [String]] = [:]
            for box in boxes {
                for (k, v) in box.qualitys where !v.isEmpty { out[k] = v }
            }
            return out
        }
    }

    // MARK: - 解析（多源 + 自动切换）
    func getMusicUrlDetailed(source: String, songId: String, quality: String,
                             timeout: TimeInterval = 15) async throws -> Resolved {
        let (snapshot, switching): ([ScriptBox], Bool) = queue.sync { (boxes, autoSwitch) }
        guard !snapshot.isEmpty else { throw RuntimeError.noEnabledScript }

        // 只尝试声明支持该平台的脚本；未声明的（旧式脚本）不过滤，保持兼容
        let supported = snapshot.filter {
            $0.supportedSources.isEmpty || $0.supportedSources.contains(source)
        }
        guard !supported.isEmpty else { throw RuntimeError.sourceNotSupported(source) }
        let candidates = switching ? supported : Array(supported.prefix(1))

        var lastError: Error = RuntimeError.noRequestHandler
        for box in candidates {
            do {
                let link = try await invoke(box: box, source: source, songId: songId,
                                            quality: quality, timeout: timeout)
                return Resolved(url: link.url, headers: link.headers, sourceName: box.name)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    /// 兼容旧签名
    func getMusicUrl(source: String, songId: String, quality: String,
                     timeout: TimeInterval = 15) async throws -> URL {
        try await getMusicUrlDetailed(source: source, songId: songId,
                                      quality: quality, timeout: timeout).url
    }

    // MARK: 单个脚本的一次调用（带超时，避免坏脚本阻塞自动切换）
    private func invoke(box: ScriptBox, source: String, songId: String,
                        quality: String, timeout: TimeInterval) async throws -> RawLink {
        try await withCheckedThrowingContinuation { continuation in
            let guardBox = CompletionGuard { result in
                switch result {
                case .success(let link): continuation.resume(returning: link)
                case .failure(let error): continuation.resume(throwing: error)
                }
            }
            let timeoutItem = DispatchWorkItem {
                guardBox.finish(.failure(RuntimeError.timeout))
            }
            let timeoutBox = TimeoutBox(timeoutItem)
            queue.asyncAfter(deadline: .now() + timeout, execute: timeoutItem)

            DispatchQueue.main.async {
                let ctx = box.context
                guard let fn = ctx.objectForKeyedSubscript("__lxInvoke") else {
                    timeoutBox.item.cancel()
                    guardBox.finish(.failure(RuntimeError.noRequestHandler))
                    return
                }
                // 官方协议：on(EVENT_NAMES.request, ({action, source, info}) => Promise)
                // info = { type: 音质, musicInfo: 歌曲信息对象 }
                // musicInfo 同时给 id / songmid / hash，覆盖不同脚本取 ID 的字段差异。
                let musicInfo: [String: Any] = [
                    "id": songId, "songmid": songId, "hash": songId,
                    "songId": songId, "name": "", "source": source
                ]
                let payload: [String: Any] = [
                    "action": "musicUrl",
                    "source": source,
                    "info": ["type": quality, "musicInfo": musicInfo]
                ]

                let callback: @convention(block) (JSValue?, JSValue?) -> Void = { value, error in
                    timeoutBox.item.cancel()
                    if let error = error, !error.isNull, !error.isUndefined {
                        guardBox.finish(.failure(RuntimeError.scriptFailed(
                            error.toString() ?? "未知错误")))
                        return
                    }
                    guard let value = value, !value.isNull, !value.isUndefined else {
                        guardBox.finish(.failure(RuntimeError.scriptFailed("脚本返回空值")))
                        return
                    }
                    // 官方协议通常返回 URL 字符串；部分音源返回
                    // { url, headers } 对象携带防盗链头（Referer / User-Agent / Cookie）。
                    // v2.4 起两种都支持，并把 headers 透传给播放与下载链路。
                    if let link = LXRuntime.parseLink(value) {
                        guardBox.finish(.success(link))
                    } else {
                        guardBox.finish(.failure(RuntimeError.scriptFailed(
                            "脚本未返回有效播放链接：\(value.toString() ?? "空")")))
                    }
                }
                fn.call(withArguments: [payload, callback as Any])
            }
        }
    }

    // MARK: 换链结果解析（字符串 / 对象 / 防盗链头）
    private static func parseLink(_ value: JSValue) -> RawLink? {
        if value.isString, let str = value.toString() {
            guard let url = normalizedURL(str) else { return nil }
            return RawLink(url: url, headers: [:])
        }
        if value.isObject, let raw = value.toDictionary() {
            let dict = lxStringDict(raw)
            var urlString: String?
            for key in ["url", "link", "musicUrl", "src", "data"] {
                if let s = dict[key] as? String, !s.isEmpty { urlString = s; break }
            }
            var headers: [String: String] = [:]
            for key in ["headers", "header", "requestHeaders"] {
                let h = lxStringDict(dict[key])
                for (k, v) in h { headers[k] = "\(v)" }
            }
            if let s = urlString, let url = normalizedURL(s) {
                return RawLink(url: url, headers: headers)
            }
            if !headers.isEmpty, let s = value.toString(), let url = normalizedURL(s) {
                return RawLink(url: url, headers: headers)
            }
        }
        if let s = value.toString(), let url = normalizedURL(s) {
            return RawLink(url: url, headers: [:])
        }
        return nil
    }

    /// 统一收敛成 https：网易云签名直链 http/https 均可访问，
    /// 但 http 在 iOS 上受 ATS 与运营商劫持影响更大，且实测 https 同样返回 200。
    private static func normalizedURL(_ raw: String) -> URL? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !s.hasPrefix("undefined"), !s.hasPrefix("[object"),
              s.hasPrefix("http://") || s.hasPrefix("https://") else { return nil }
        var comps = URLComponents(string: s)
        if comps?.scheme == "http" { comps?.scheme = "https" }
        guard let url = comps?.url, url.host != nil else { return nil }
        return url
    }

    // MARK: - globalThis.lx 宿主环境（每个 context 独立一套）
    private func installHostAPIs(on ctx: JSContext, state: LoaderState, name: String) {
        // ① console：真实脚本大量使用，缺失会在初始化第一行抛异常
        let console = JSValue(newObjectIn: ctx)
        let logBlock: @convention(block) (JSValue) -> Void = { value in
            NSLog("[NasTune:LX] %@", String((value.toString() ?? "").prefix(500)))
        }
        for key in ["log", "info", "warn", "error", "debug"] {
            console?.setValue(logBlock, forProperty: key)
        }
        ctx.setObject(console, forKeyedSubscript: "console" as NSString)

        // ② lx 主对象
        let lx = JSValue(newObjectIn: ctx)
        lx?.setValue("2.0.0", forProperty: "version")
        lx?.setValue("mobile", forProperty: "env")

        let info = JSValue(newObjectIn: ctx)
        info?.setValue(name, forProperty: "name")
        info?.setValue("", forProperty: "description")
        info?.setValue("", forProperty: "version")
        info?.setValue("", forProperty: "author")
        info?.setValue("", forProperty: "homepage")
        lx?.setValue(info, forProperty: "currentScriptInfo")

        let eventNames = JSValue(newObjectIn: ctx)
        eventNames?.setValue("inited", forProperty: "inited")
        eventNames?.setValue("request", forProperty: "request")
        eventNames?.setValue("updateAlert", forProperty: "updateAlert")
        lx?.setValue(eventNames, forProperty: "EVENT_NAMES")

        // ③ on：官方注册 request 事件；同时兼容旧式 "musicUrl" 回调协议
        let onBlock: @convention(block) (String, JSValue) -> Void = { event, handler in
            if event == "request" { state.requestHandler = handler }
            else if event == "musicUrl" { state.legacyHandler = handler }
        }
        lx?.setValue(onBlock, forProperty: "on")

        // ④ send：解析 inited 的 sources 能力声明（含各源音质）
        let sendBlock: @convention(block) (String, JSValue?) -> Void = { event, data in
            guard event == "inited" else { return }   // updateAlert 不影响功能
            let dict = lxStringDict(data?.toDictionary())
            let sources = lxStringDict(dict["sources"])
            guard !sources.isEmpty else { return }
            var parsed: [String: [String]] = [:]
            for (key, value) in sources {
                let qs = lxStringDict(value)["qualitys"] as? [String] ?? []
                parsed[key] = qs
            }
            state.lock.lock()
            state.sources = parsed
            state.lock.unlock()
        }
        lx?.setValue(sendBlock, forProperty: "send")

        // ⑤ request：官方签名 (url, options, callback(err, resp, body))
        //    脚本会自己带 X-API-Key 等 header（卡密写在脚本 URL 里），宿主不注入任何凭据。
        let requestBlock: @convention(block) (String, JSValue?, JSValue?) -> Void = { urlString, optionsValue, callback in
            guard let url = URL(string: urlString) else {
                callback?.call(withArguments: ["无效的 URL", NSNull(), NSNull()])
                return
            }
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            let opts = lxStringDict(optionsValue?.toDictionary())
            if let method = opts["method"] as? String { request.httpMethod = method }
            for (k, v) in lxStringDict(opts["headers"]) {
                request.setValue("\(v)", forHTTPHeaderField: k)
            }
            if let body = opts["body"] as? String {
                request.httpBody = body.data(using: .utf8)
            } else if let body = opts["body"] as? [String: Any],
                      let data = try? JSONSerialization.data(withJSONObject: body) {
                request.httpBody = data
            }
            if let ms = opts["timeout"] as? Double { request.timeoutInterval = ms / 1000.0 }
            else { request.timeoutInterval = 20 }

            let callbackBox = JSValueBox(callback)
            let task = URLSession.shared.dataTask(with: request) { data, response, error in
                let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                let headers = lxStringDict((response as? HTTPURLResponse)?.allHeaderFields)
                // 官方 resp 对象：statusCode / headers / body；第三参数单独再给 body 字符串
                let resp: [String: Any] = [
                    "statusCode": status, "status": status,
                    "headers": headers, "body": text
                ]
                let err: Any = error.map { $0.localizedDescription as Any } ?? NSNull()
                // JSContext 非线程安全且 Promise 依赖主线程 runloop：回主线程再调用 JS 回调
                DispatchQueue.main.async {
                    callbackBox.value?.call(withArguments: [err, resp, text])
                }
            }
            task.resume()
        }
        lx?.setValue(requestBlock, forProperty: "request")

        // ⑥ btoa / atob（脚本与 utils 都依赖）
        let btoaBlock: @convention(block) (String) -> String = { s in
            Data(s.utf8).base64EncodedString()
        }
        let atobBlock: @convention(block) (String) -> String = { s in
            guard let d = Data(base64Encoded: s) else { return "" }
            return String(data: d, encoding: .utf8) ?? ""
        }
        ctx.setObject(btoaBlock, forKeyedSubscript: "btoa" as NSString)
        ctx.setObject(atobBlock, forKeyedSubscript: "atob" as NSString)

        // ⑦ lx.utils：buffer / crypto / zlib
        //    注意：Swift block 必须先注入，再执行定义 __lxUtils 的脚本——
        //    对象字面量里的 `md5: globalThis.__lxMd5` 会立即求值，顺序反了就是 undefined。
        //    UTF-8 转换用纯 JS 实现，不依赖 JSC 里不保证存在的 escape/unescape。
        let md5Block: @convention(block) (String) -> String = { s in
            let digest = Insecure.MD5.hash(data: Data(s.utf8))
            return digest.map { String(format: "%02x", $0) }.joined()
        }
        let randomBlock: @convention(block) (Int) -> String = { size in
            let n = max(1, min(size, 1024))
            var bytes = [UInt8](repeating: 0, count: n)
            for i in 0..<n { bytes[i] = UInt8.random(in: 0...255) }
            return bytes.map { String(format: "%02x", $0) }.joined()
        }
        let unsupported: @convention(block) (String) -> String = { what in
            "NasTune: \(what) 未在此宿主实现"
        }
        ctx.setObject(md5Block, forKeyedSubscript: "__lxMd5" as NSString)
        ctx.setObject(randomBlock, forKeyedSubscript: "__lxRandomBytes" as NSString)
        ctx.setObject(unsupported, forKeyedSubscript: "__lxUnsupported" as NSString)

        ctx.evaluateScript("""
            globalThis.__lxUtf8Bytes = function(str) {
              var out = [];
              for (var i = 0; i < str.length; i++) {
                var c = str.charCodeAt(i);
                if (c < 0x80) { out.push(c); }
                else if (c < 0x800) { out.push(0xc0 | (c >> 6), 0x80 | (c & 63)); }
                else if (c >= 0xd800 && c <= 0xdbff && i + 1 < str.length) {
                  var cp = 0x10000 + ((c - 0xd800) << 10) + (str.charCodeAt(i + 1) - 0xdc00);
                  out.push(0xf0 | (cp >> 18), 0x80 | ((cp >> 12) & 63),
                           0x80 | ((cp >> 6) & 63), 0x80 | (cp & 63));
                  i++;
                } else { out.push(0xe0 | (c >> 12), 0x80 | ((c >> 6) & 63), 0x80 | (c & 63)); }
              }
              return out;
            };
            globalThis.__lxBytesUtf8 = function(bytes) {
              var s = '', i = 0, c, c2, c3, c4;
              while (i < bytes.length) {
                c = bytes[i++] & 255;
                if (c < 0x80) { s += String.fromCharCode(c); }
                else if (c < 0xe0) { c2 = bytes[i++] & 255; s += String.fromCharCode(((c & 31) << 6) | (c2 & 63)); }
                else if (c < 0xf0) { c2 = bytes[i++] & 255; c3 = bytes[i++] & 255;
                  s += String.fromCharCode(((c & 15) << 12) | ((c2 & 63) << 6) | (c3 & 63)); }
                else { c2 = bytes[i++] & 255; c3 = bytes[i++] & 255; c4 = bytes[i++] & 255;
                  var cp = ((c & 7) << 18) | ((c2 & 63) << 12) | ((c3 & 63) << 6) | (c4 & 63);
                  cp -= 0x10000;
                  s += String.fromCharCode(0xd800 + (cp >> 10), 0xdc00 + (cp & 1023)); }
              }
              return s;
            };
            globalThis.__lxUtils = {
              buffer: {
                from: function(input, enc) {
                  if (typeof input !== 'string') return Array.from(input || []);
                  if (enc === 'base64') {
                    var bin = globalThis.atob(input), out = [];
                    for (var i = 0; i < bin.length; i++) out.push(bin.charCodeAt(i) & 255);
                    return out;
                  }
                  if (enc === 'hex') {
                    var out = [];
                    for (var i = 0; i + 1 < input.length; i += 2)
                      out.push(parseInt(input.substr(i, 2), 16));
                    return out;
                  }
                  return globalThis.__lxUtf8Bytes(input);
                },
                bufToString: function(buf, enc) {
                  var bytes = Array.from(buf || []), s = '', i;
                  if (enc === 'base64') {
                    for (i = 0; i < bytes.length; i++) s += String.fromCharCode(bytes[i] & 255);
                    return globalThis.btoa(s);
                  }
                  if (enc === 'hex') return bytes.map(function(b){ return ('0'+(b & 255).toString(16)).slice(-2); }).join('');
                  return globalThis.__lxBytesUtf8(bytes);
                }
              },
              crypto: {
                md5: globalThis.__lxMd5,
                randomBytes: globalThis.__lxRandomBytes,
                aesEncrypt: function(){ throw new Error(globalThis.__lxUnsupported('aesEncrypt')); },
                rsaEncrypt: function(){ throw new Error(globalThis.__lxUnsupported('rsaEncrypt')); }
              },
              zlib: {
                inflate: function(){ return Promise.reject(new Error(globalThis.__lxUnsupported('zlib.inflate'))); },
                deflate: function(){ return Promise.reject(new Error(globalThis.__lxUnsupported('zlib.deflate'))); }
              }
            };
        """)
        lx?.setValue(ctx.objectForKeyedSubscript("__lxUtils"), forProperty: "utils")

        // ⑧ setTimeout / clearTimeout（官方移动端可用的宿主 API）
        let setTimeoutBlock: @convention(block) (JSValue, Double) -> String = { fn, ms in
            let id = UUID().uuidString
            let fnBox = JSValueBox(fn)
            let work = DispatchWorkItem { fnBox.value?.call(withArguments: []) }
            state.lock.lock(); state.timers[id] = work; state.lock.unlock()
            DispatchQueue.main.asyncAfter(
                deadline: .now() + max(0, ms) / 1000.0, execute: work)
            return id
        }
        let clearTimeoutBlock: @convention(block) (String) -> Void = { id in
            state.lock.lock()
            let work = state.timers.removeValue(forKey: id)
            state.lock.unlock()
            work?.cancel()
        }
        ctx.setObject(setTimeoutBlock, forKeyedSubscript: "setTimeout" as NSString)
        ctx.setObject(clearTimeoutBlock, forKeyedSubscript: "clearTimeout" as NSString)

        // ⑨ __lxInvoke：统一包装，同时支持官方 Promise 式与旧式回调式脚本
        ctx.evaluateScript("""
            globalThis.__lxInvoke = function(payload, cb) {
              var done = false;
              function finish(value, error) {
                if (done) return;
                done = true;
                cb(value, error);
              }
              try {
                var h = globalThis.__lxRequestHandler;
                if (typeof h === 'function') {
                  var r = h(payload);
                  if (r && typeof r.then === 'function') {
                    r.then(function(v){ finish(v, null); },
                           function(e){ finish(null, (e && e.message) ? e.message : String(e)); });
                  } else {
                    finish(r, null);
                  }
                  return;
                }
                h = globalThis.__lxMusicUrlHandler;
                if (typeof h === 'function') {
                  h(payload, function(v){ finish(v, null); });
                  return;
                }
                finish(null, 'no handler');
              } catch (e) {
                finish(null, (e && e.message) ? e.message : String(e));
              }
            };
        """)

        // ⑩ 暴露 globalThis.lx（脚本用 const {...} = globalThis.lx 解构）
        ctx.setObject(lx, forKeyedSubscript: "lx" as NSString)
    }
}

/// JSC 的 `toDictionary()` 常返回 `[AnyHashable: Any]` 或 `NSDictionary`，
/// 直接 `as? [String: Any]` 在嵌套对象上可能失败，统一收敛成字符串键字典。
private func lxStringDict(_ value: Any?) -> [String: Any] {
    guard let value = value else { return [:] }
    if let d = value as? [String: Any] { return d }
    if let d = value as? [AnyHashable: Any] {
        var out: [String: Any] = [:]
        for (k, v) in d { if let key = k as? String { out[key] = v } }
        return out
    }
    if let d = value as? NSDictionary {
        var out: [String: Any] = [:]
        for (k, v) in d { if let key = k as? String { out[key] = v } }
        return out
    }
    return [:]
}

#endif
