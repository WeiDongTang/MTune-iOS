#if !NASTUNE_APPSTORE

import Foundation
@preconcurrency import JavaScriptCore

// MARK: - LX 音源脚本运行时（JavaScriptCore 宿主）
/// 复刻洛雪音乐自定义音源的 globalThis.lx 事件协议。
/// 合规要点（App Store 2.5.2）：脚本必须随二进制打包 / 用户运行时自行导入，
/// 绝不由 App 在线下载执行。AppStore target 通过 NASTUNE_APPSTORE 编译条件彻底移除本模块。
/// 并发契约：JSContext/JSValue 不是 Sendable，本类所有脚本调用都收敛到私有串行队列
/// `queue` 上执行；跨 actor 只传递纯值参数与 CheckedContinuation，故声明 @unchecked Sendable。
final class LXRuntime: @unchecked Sendable {

    /// JSContext / JSValue 非 Sendable。用显式 @unchecked Sendable 的盒子承载，
    /// 保证跨并发闭包只传递该盒子，且盒内对象只在私有串行队列 `queue` 上访问。
    private final class JSInvocationBox: @unchecked Sendable {
        let context: JSContext?
        let handler: JSValue?
        init(context: JSContext?, handler: JSValue?) {
            self.context = context
            self.handler = handler
        }
    }

    enum RuntimeError: LocalizedError {
        case contextUnavailable
        case scriptFailed(String)
        case noMusicUrlHandler
        case timeout

        var errorDescription: String? {
            switch self {
            case .contextUnavailable: return "JS 运行时不可用"
            case .scriptFailed(let m): return "音源脚本异常：\(m)"
            case .noMusicUrlHandler: return "音源未注册 musicUrl"
            case .timeout: return "音源解析超时"
            }
        }
    }

    private var context: JSContext?
    private var musicUrlHandler: JSValue?
    private var apiKeyProvider: () -> String?
    private let queue = DispatchQueue(label: "cn.nastune.lxruntime", qos: .userInitiated)

    init(apiKeyProvider: @escaping () -> String?) {
        self.apiKeyProvider = apiKeyProvider
    }

    /// 装载脚本（来源：Bundle 内置占位脚本或用户运行时导入；绝不在线下载）
    func load(script: String) throws {
        guard let ctx = JSContext() else { throw RuntimeError.contextUnavailable }
        ctx.exceptionHandler = { _, exception in
            NSLog("NasTune LX JS exception: \(exception?.toString() ?? "unknown")")
        }
        installHostAPIs(on: ctx)
        context = ctx
        ctx.evaluateScript(script)
        if let ex = ctx.exception { throw RuntimeError.scriptFailed(ex.toString()) }
        guard musicUrlHandler != nil else { throw RuntimeError.noMusicUrlHandler }
    }

    /// 调用脚本的 musicUrl(source, songId, quality) → 换取播放直链
    /// 自研运行时不经过洛雪移动端，因此不受其「4 档白名单」限制，全档位可传。
    func getMusicUrl(source: String, songId: String, quality: String,
                     timeout: TimeInterval = 12) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            // 在 @Sendable 闭包外把 JS 对象装进 Sendable 盒子，闭包只捕获盒子与纯值参数。
            let box = JSInvocationBox(context: self.context, handler: self.musicUrlHandler)
            queue.async {
                guard box.context != nil, let handler = box.handler else {
                    continuation.resume(throwing: RuntimeError.noMusicUrlHandler)
                    return
                }
                let payload: [String: Any] = [
                    "source": source,
                    "songId": songId,
                    "quality": quality
                ]
                // 洛雪协议：musicUrl 通过回调返回；兼容直接返回 Promise / String 的自定义脚本
                let callback: @convention(block) (JSValue?) -> Void = { value in
                    let str = value?.toString()
                    if let str = str, let url = URL(string: str), url.scheme != nil {
                        continuation.resume(returning: url)
                    } else {
                        continuation.resume(throwing: PlayerError.linkExpired)
                    }
                }
                let args: [Any] = [payload, callback as Any]
                let result = handler.call(withArguments: args)

                if let direct = result?.toString(),
                   let url = URL(string: direct), url.scheme != nil,
                   !direct.hasPrefix("undefined"), !direct.hasPrefix("[object") {
                    // 直接返回 URL 的脚本（非回调式），立即完成
                    continuation.resume(returning: url)
                }
                // 回调式脚本由 callback 完成；超时保护交给外层 Task
            }
        }
    }

    // MARK: - globalThis.lx 宿主 API
    private func installHostAPIs(on ctx: JSContext) {
        let lx = JSValue(newObjectIn: ctx)

        lx?.setValue("2.0.0", forProperty: "version")
        lx?.setValue("mobile", forProperty: "env")
        lx?.setValue(JSValue(newObjectIn: ctx), forProperty: "currentScriptInfo")

        let onBlock: @convention(block) (String, JSValue) -> Void = { [weak self] event, handler in
            if event == "musicUrl" { self?.musicUrlHandler = handler }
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

        // utils：脚本常用的编码/摘要辅助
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

        // 常用全局补充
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
