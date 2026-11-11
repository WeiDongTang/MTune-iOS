#if !NASTUNE_APPSTORE

import Foundation
@preconcurrency import JavaScriptCore

// MARK: - LX 音源脚本运行时（JavaScriptCore 宿主，v2.2 多源版）
/// 复刻洛雪音乐自定义音源的 globalThis.lx 事件协议。
/// v2.2：支持同时装载多个自定义源脚本（对应「自定义源管理」列表）、按源路由 musicUrl，
///       并在「自动切换音源」开启时，首个源失败后依次尝试其它已启用源。
/// 合规：仅 Sideload 变体编译本文件；App Store 变体由 NASTUNE_APPSTORE 编译条件整块移除，
///       不存在「在线下载脚本执行」的合规问题。URL 导入只在 Sideload 变体可用。
/// 并发契约：JSContext/JSValue 非 Sendable，全部经 @unchecked Sendable 盒子承载，
///          且只在私有串行队列 `queue` 上访问；跨 actor 只传纯值参数与 CheckedContinuation。
final class LXRuntime: @unchecked Sendable {

    /// 单个已装载脚本的 JS 对象盒子（每个源一个独立 JSContext，互不污染全局 lx）
    private final class JSInvocationBox: @unchecked Sendable {
        let context: JSContext?
        let handler: JSValue?
        let name: String
        let id: String
        init(context: JSContext?, handler: JSValue?, name: String, id: String) {
            self.context = context
            self.handler = handler
            self.name = name
            self.id = id
        }
    }

    /// 装载期临时持有每个 context 注册进来的 musicUrl handler
    private final class HandlerHolder: @unchecked Sendable {
        var handler: JSValue?
    }

    /// 保证 CheckedContinuation 只被 resume 一次（回调 / 直接返回 / 超时三者竞争）
    private final class CompletionGuard: @unchecked Sendable {
        private let lock = NSLock()
        private var finished = false
        private let body: (Result<URL, Error>) -> Void

        init(_ body: @escaping (Result<URL, Error>) -> Void) { self.body = body }

        func finish(_ result: Result<URL, Error>) {
            lock.lock()
            guard !finished else { lock.unlock(); return }
            finished = true
            lock.unlock()
            body(result)
        }
    }

    enum RuntimeError: LocalizedError {
        case contextUnavailable
        case scriptFailed(String)
        case noMusicUrlHandler
        case timeout
        case noEnabledScript

        var errorDescription: String? {
            switch self {
            case .contextUnavailable: return "JS 运行时不可用"
            case .scriptFailed(let m): return "音源脚本异常：\(m)"
            case .noMusicUrlHandler:  return "音源未注册 musicUrl"
            case .timeout:            return "音源解析超时"
            case .noEnabledScript:    return "尚未导入或启用任何自定义音源"
            }
        }
    }

    /// 解析结果：除直链外带上实际命中的源名，供 UI 显示「已自动切换」
    struct Resolved {
        let url: URL
        let sourceName: String
    }

    private var boxes: [JSInvocationBox] = []
    private var autoSwitch: Bool = true
    private let apiKeyProvider: () -> String?
    private let queue = DispatchQueue(label: "cn.nastune.lxruntime", qos: .userInitiated)

    init(apiKeyProvider: @escaping () -> String?) {
        self.apiKeyProvider = apiKeyProvider
    }

    /// 重新装载全部已启用脚本（编辑/启用/删除/刷新后由 UI 层触发）
    /// - Parameter autoSwitch: 对应「自动切换音源」开关；关闭时只用第一个启用的源
    func reload(scripts: [(id: String, name: String, script: String)], autoSwitch: Bool) {
        queue.sync {
            self.autoSwitch = autoSwitch
            self.boxes.removeAll()
            for item in scripts {
                guard let context = JSContext() else { continue }
                context.exceptionHandler = { _, exception in
                    NSLog("NasTune LX JS exception [\(item.name)]: \(exception?.toString() ?? "unknown")")
                }
                let holder = HandlerHolder()
                installHostAPIs(on: context, holder: holder, scriptName: item.name)
                context.evaluateScript(item.script)
                if context.exception == nil, let handler = holder.handler {
                    boxes.append(JSInvocationBox(context: context, handler: handler,
                                                 name: item.name, id: item.id))
                }
            }
        }
    }

    /// 单脚本兼容入口（旧调用点 / 测试替身）
    func load(script: String) throws {
        guard let context = JSContext() else { throw RuntimeError.contextUnavailable }
        let holder = HandlerHolder()
        installHostAPIs(on: context, holder: holder, scriptName: "自定义音源")
        context.evaluateScript(script)
        if let ex = context.exception { throw RuntimeError.scriptFailed(ex.toString()) }
        guard let handler = holder.handler else { throw RuntimeError.noMusicUrlHandler }
        queue.sync {
            boxes = [JSInvocationBox(context: context, handler: handler,
                                     name: "自定义音源", id: "single")]
        }
    }

    var loadedSourceNames: [String] {
        queue.sync { boxes.map { $0.name } }
    }

    var hasLoadedScripts: Bool {
        queue.sync { !boxes.isEmpty }
    }

    // MARK: 解析（自动切换音源）
    func getMusicUrlDetailed(source: String, songId: String, quality: String,
                             timeout: TimeInterval = 12) async throws -> Resolved {
        let snapshot: [JSInvocationBox] = queue.sync { boxes }
        guard !snapshot.isEmpty else { throw RuntimeError.noEnabledScript }
        let candidates = autoSwitch ? snapshot : Array(snapshot.prefix(1))

        var lastError: Error = RuntimeError.noMusicUrlHandler
        for box in candidates {
            do {
                let url = try await invoke(box: box, source: source, songId: songId,
                                           quality: quality, timeout: timeout)
                return Resolved(url: url, sourceName: box.name)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    /// 兼容旧签名
    func getMusicUrl(source: String, songId: String, quality: String,
                     timeout: TimeInterval = 12) async throws -> URL {
        try await getMusicUrlDetailed(source: source, songId: songId,
                                      quality: quality, timeout: timeout).url
    }

    // MARK: 单个源的一次调用（带超时，避免坏脚本阻塞自动切换）
    private func invoke(box: JSInvocationBox, source: String, songId: String,
                        quality: String, timeout: TimeInterval) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            // CompletionGuard 保证只 resume 一次；超时与结果竞争时后者自然被忽略
            let guardBox = CompletionGuard { result in
                switch result {
                case .success(let url): continuation.resume(returning: url)
                case .failure(let error): continuation.resume(throwing: error)
                }
            }
            queue.asyncAfter(deadline: .now() + timeout) {
                guardBox.finish(.failure(RuntimeError.timeout))
            }

            queue.async {
                guard box.context != nil, let handler = box.handler else {
                    guardBox.finish(.failure(RuntimeError.noMusicUrlHandler))
                    return
                }
                let payload: [String: Any] = [
                    "source": source, "songId": songId, "quality": quality
                ]
                let callback: @convention(block) (JSValue?) -> Void = { value in
                    let str = value?.toString()
                    if let str = str, let url = URL(string: str), url.scheme != nil, !str.isEmpty {
                        guardBox.finish(.success(url))
                    } else {
                        guardBox.finish(.failure(PlayerError.linkExpired))
                    }
                }
                let result = handler.call(withArguments: [payload, callback as Any])
                if let direct = result?.toString(),
                   let url = URL(string: direct), url.scheme != nil,
                   !direct.hasPrefix("undefined"), !direct.hasPrefix("[object") {
                    guardBox.finish(.success(url))
                }
                // 回调式脚本由 callback 完成；超时由 asyncAfter 兜底
            }
        }
    }

    // MARK: - globalThis.lx 宿主 API（每个 context 独立一套）
    private func installHostAPIs(on ctx: JSContext, holder: HandlerHolder, scriptName: String) {
        let lx = JSValue(newObjectIn: ctx)

        lx?.setValue("2.0.0", forProperty: "version")
        lx?.setValue("mobile", forProperty: "env")
        let info = JSValue(newObjectIn: ctx)
        info?.setValue(scriptName, forProperty: "name")
        lx?.setValue(info, forProperty: "currentScriptInfo")

        let onBlock: @convention(block) (String, JSValue) -> Void = { event, handler in
            if event == "musicUrl" { holder.handler = handler }
        }
        lx?.setValue(onBlock, forProperty: "on")

        let sendBlock: @convention(block) (String, JSValue?) -> Void = { event, _ in
            NSLog("NasTune LX event: \(event)")
        }
        lx?.setValue(sendBlock, forProperty: "send")

        // lx.request：脚本换取直链时使用的网络出口（带 X-API-Key）
        let requestBlock: @convention(block) (String, JSValue?, JSValue?) -> Void = { [weak self] urlString, options, callback in
            guard let url = URL(string: urlString) else { return }
            var request = URLRequest(url: url)
            request.timeoutInterval = 15
            if let key = self?.apiKeyProvider(), !key.isEmpty {
                request.setValue(key, forHTTPHeaderField: "X-API-Key")
            }
            URLSession.shared.dataTask(with: request) { data, _, error in
                let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                DispatchQueue.main.async {
                    if let error = error {
                        callback?.call(withArguments: [error.localizedDescription, NSNull(), NSNull()])
                    } else {
                        callback?.call(withArguments: [NSNull(), text, NSNull()])
                    }
                }
            }.resume()
        }
        lx?.setValue(requestBlock, forProperty: "request")

        let utils = JSValue(newObjectIn: ctx)
        let b64: @convention(block) (String) -> String = { s in
            Data(s.utf8).base64EncodedString()
        }
        utils?.setValue(b64, forProperty: "str2base64")
        let unb64: @convention(block) (String) -> String = { s in
            guard let d = Data(base64Encoded: s) else { return "" }
            return String(data: d, encoding: .utf8) ?? ""
        }
        utils?.setValue(unb64, forProperty: "base642str")
        lx?.setValue(utils, forProperty: "utils")

        ctx.setObject(lx, forKeyedSubscript: "lx" as NSString)

        ctx.evaluateScript("""
            if (typeof globalThis.lx === 'undefined') { globalThis.lx = lx; }
            if (typeof globalThis.atob === 'undefined') {
              globalThis.atob = function(s){ return lx.utils.base642str(s); };
            }
            if (typeof globalThis.btoa === 'undefined') {
              globalThis.btoa = function(s){ return lx.utils.str2base64(s); };
            }
        """)
    }
}

#endif
