import Foundation
import AVFoundation

// MARK: - 播放错误
enum NASStreamError: LocalizedError {
    case http(Int)
    case server(Int)
    case serverMessage(String)
    case invalidResponse
    case cancelled
    case unreachable(String)

    var errorDescription: String? {
        switch self {
        case .http(let code):
            return "NAS 播放地址返回 HTTP \(code)"
        case .server(let code):
            return "NAS 会话已失效（错误码 \(code)），重登后仍失败"
        case .serverMessage(let message):
            return "NAS 播放地址返回错误：\(message)"
        case .invalidResponse:
            return "NAS 播放地址未返回可识别的音频数据"
        case .cancelled:
            return "NAS 播放已取消"
        case .unreachable(let host):
            return "无法连接 NAS（\(host)）。请检查外网端口映射与 DDNS 解析，并确认网络可达"
        }
    }
}

// MARK: - NAS 音频资源加载器（v3.3.3）
/// 把 NAS 直链包装成自定义 scheme，由本类用 URLSession 带鉴权头自行请求，
/// 完整绕开 `AVURLAssetHTTPHeaderFieldsKey` 这个私有 key —— 它在 iOS 17 上对
/// 重定向 / 非标端口 / Cookie 注入不稳定，是群晖 NAS 放不出来的主因之一。
///
/// 同时承担 primuse `SynologyAudioStationClient.raw / fetchRange` 的职责：
/// HTTP 状态校验、二进制端点回 JSON 错误体的识别、会话失效重解析、Range 支持、
/// Content-Type / Content-Length 填充。所有服务（群晖 AS / WebDAV / 飞牛 / Subsonic）
/// 都走同一条链路，鉴权头每次请求都由我们自己注入，不再依赖播放器。
///
/// 流式交付（build 8）：此前用 `URLSession.data(for:)` 把**整个响应体缓冲完**
/// 才交给 AVPlayer —— 内网带宽高感知不到，手机流量下载整首 FLAC 要十几秒，
/// 表现为「点击后一直没反应」。现改为 URLSessionDataDelegate 逐块接收、
/// 逐块 respond，播放器拿到开头几块即出声（primuse「边下边解」同款）。
final class NASStreamLoader: NSObject, AVAssetResourceLoaderDelegate {

    /// 自定义 scheme：只要不是 http/https/file，AVFoundation 就会走 resourceLoader。
    static let scheme = "mtunenas"

    let proxyURL: URL
    let loaderQueue = DispatchQueue(label: "cn.mtune.nas.resource", qos: .userInitiated)

    private let refresh: @MainActor () async throws -> NASPlayback
    private let baseConfiguration: URLSessionConfiguration
    private let lock = NSLock()

    private var playback: NASPlayback
    private var invalidated = false
    private var lastErrorMessage: String?
    /// 播放诊断：AVPlayer 到底有没有发起数据请求、是否有请求仍在途。
    /// 看门狗据此区分「播放器没发请求」和「请求发出但服务端无响应」。
    private var requestStartedCount = 0
    private var inFlightCount = 0
    /// 在途流式会话，invalidate 时统一取消。
    private var activeSessions: [URLSession] = []

    init(playback: NASPlayback,
         refresh: @escaping @MainActor () async throws -> NASPlayback) {
        let id = UUID().uuidString
        self.proxyURL = URL(string: "\(Self.scheme)://stream/\(id)")!
        self.playback = playback
        self.refresh = refresh
        let configuration = URLSessionConfiguration.ephemeral
        // primuse：只靠 URL 里的 _sid / query 认证，不让 Cookie 存储插手。
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 600
        self.baseConfiguration = configuration
        super.init()
    }

    func invalidate() {
        lock.lock()
        invalidated = true
        let sessions = activeSessions
        activeSessions = []
        lock.unlock()
        sessions.forEach { $0.invalidateAndCancel() }
    }

    deinit {
        lock.lock()
        let sessions = activeSessions
        activeSessions = []
        lock.unlock()
        sessions.forEach { $0.invalidateAndCancel() }
    }

    /// 播放失败时给 UI 的最后一条明确原因（不含凭据）。
    func lastError() -> String? {
        lock.lock(); defer { lock.unlock() }
        return lastErrorMessage
    }

    /// 播放诊断快照：已发起的请求数与仍在途的请求数（线程安全）。
    /// requests == 0 → AVPlayer 根本没走 resourceLoader；
    /// inFlight > 0 → 请求已发出但服务端迟迟不回（端口通、响应慢或被挂起）。
    func requestDiagnostics() -> (requests: Int, inFlight: Int) {
        lock.lock(); defer { lock.unlock() }
        return (requestStartedCount, inFlightCount)
    }

    private func isInvalidated() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return invalidated
    }

    private func recordError(_ message: String) {
        lock.lock(); defer { lock.unlock() }
        lastErrorMessage = message
    }

    // MARK: - AVAssetResourceLoaderDelegate

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                         shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        guard !isInvalidated() else { return false }
        Task { [weak self] in
            guard let self else { return }
            await self.fulfill(loadingRequest)
        }
        return true
    }

    // MARK: - 流式请求桥接

    /// 把 URLSessionDataDelegate 的回调桥接成 AsyncStream，供 fulfill 逐块消费。
    private enum StreamEvent {
        case response(URLResponse)
        case data(Data)
        case done(Error?)
    }

    private final class StreamBridge: NSObject, URLSessionDataDelegate {
        let continuation: AsyncStream<StreamEvent>.Continuation

        init(continuation: AsyncStream<StreamEvent>.Continuation) {
            self.continuation = continuation
        }

        func urlSession(_ session: URLSession,
                        dataTask: URLSessionDataTask,
                        didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            continuation.yield(.response(response))
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            continuation.yield(.data(data))
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            continuation.yield(.done(error))
            continuation.finish()
        }
    }

    private func makeStreamSession() -> (URLSession, AsyncStream<StreamEvent>) {
        var continuation: AsyncStream<StreamEvent>.Continuation!
        let stream = AsyncStream<StreamEvent> { continuation = $0 }
        let bridge = StreamBridge(continuation: continuation!)
        let configuration = baseConfiguration.copy() as! URLSessionConfiguration
        let session = URLSession(configuration: configuration, delegate: bridge, delegateQueue: nil)
        lock.lock()
        activeSessions.append(session)
        lock.unlock()
        return (session, stream)
    }

    private func retireStreamSession(_ session: URLSession) {
        lock.lock()
        activeSessions.removeAll { $0 === session }
        lock.unlock()
        session.invalidateAndCancel()
    }

    // MARK: - 请求填充

    private func fulfill(_ request: AVAssetResourceLoadingRequest) async {
        guard !request.isCancelled, !request.isFinished, !isInvalidated() else { return }
        lock.lock()
        requestStartedCount += 1
        inFlightCount += 1
        lock.unlock()
        defer {
            lock.lock()
            inFlightCount -= 1
            lock.unlock()
        }
        do {
            try await streamResponse(request, allowRefresh: true)
        } catch {
            guard !request.isCancelled, !request.isFinished else { return }
            let message = error.localizedDescription
            recordError(message)
            request.finishLoading(with: error)
        }
    }

    /// 会话类错误码时重登再重试一次（与 primuse renewsSession 对齐）。
    private func streamResponse(_ request: AVAssetResourceLoadingRequest, allowRefresh: Bool) async throws {
        do {
            try await streamOnce(request)
        } catch NASStreamError.server(let code) where allowRefresh && Self.renewsSession(after: code) {
            let fresh = try await refresh()
            writePlayback(fresh)
            try await streamOnce(request)
        }
    }

    /// 打开一条流式请求，逐块 respond；响应头里的长度 / MIME / Range 支持情况
    /// 直接回填 contentInformationRequest（不再需要独立的 0-0 探测请求）。
    private func streamOnce(_ request: AVAssetResourceLoadingRequest) async throws {
        let pb = readPlayback()
        let dataRequest = request.dataRequest
        let offset = max(0, dataRequest?.requestedOffset ?? 0)

        // Range 头：探测请求取 0-0；「剩余全部」用开区间，避免依赖本地已知总长。
        let rangeHeader: String
        if dataRequest == nil {
            rangeHeader = "bytes=0-0"
        } else if dataRequest!.requestsAllDataToEndOfResource {
            rangeHeader = "bytes=\(offset)-"
        } else {
            let length = Int64(max(1, dataRequest!.requestedLength))
            rangeHeader = "bytes=\(offset)-\(offset + length - 1)"
        }

        var urlRequest = URLRequest(url: pb.url)
        urlRequest.cachePolicy = .reloadIgnoringLocalCacheData
        for (field, value) in pb.headers where !Self.forbiddenHeaders.contains(field.lowercased()) {
            urlRequest.setValue(value, forHTTPHeaderField: field)
        }
        urlRequest.setValue(rangeHeader, forHTTPHeaderField: "Range")
        urlRequest.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        urlRequest.setValue("MTune/3.3 (iOS)", forHTTPHeaderField: "User-Agent")

        let (session, stream) = makeStreamSession()
        // 无论正常结束还是抛错，都要把这条流式会话收掉。
        defer { retireStreamSession(session) }
        let task = session.dataTask(with: urlRequest)
        task.resume()

        var iterator = stream.makeAsyncIterator()
        guard !request.isCancelled, !request.isFinished else { return }
        guard let first = await iterator.next(), case .response(let rawResponse) = first,
              let http = rawResponse as? HTTPURLResponse else {
            throw NASStreamError.invalidResponse
        }
        let status = http.statusCode
        if status >= 400 { throw NASStreamError.http(status) }
        let rangeSupported = status == 206

        // 总长度：206 优先取 Content-Range 尾段，否则取 Content-Length。
        let totalLength = Self.totalLength(from: http)
            ?? (http.expectedContentLength > 0 ? Int64(http.expectedContentLength) : nil)
        let mime = http.value(forHTTPHeaderField: "Content-Type")
        let contentType = pb.contentTypeHint
            ?? NASAudioFormat.uti(fileExtension: pb.fileExtension, mime: mime)
        if let info = request.contentInformationRequest {
            info.contentType = contentType
            if let totalLength { info.contentLength = max(1, totalLength) }
            info.isByteRangeAccessSupported = rangeSupported
        }
        guard dataRequest != nil else {
            // 探测请求（只问元数据）：拿到响应头即可收尾。
            request.finishLoading()
            return
        }

        // 服务端忽略 Range 回整份文件时，先丢弃 offset 之前的部分再交付。
        var bytesToSkip: Int64 = (status == 200 && offset > 0) ? offset : 0
        // 错误体识别缓冲：前 64 字节如果是 JSON/HTML 错误信封就不当音频交付。
        var headBuffer = Data()
        var headChecked = false
        var respondedBytes: Int64 = 0

        for await event in iterator {
            if request.isCancelled || request.isFinished || isInvalidated() { return }
            switch event {
            case .response:
                continue
            case .data(var chunk):
                if !headChecked {
                    headBuffer.append(chunk.prefix(64))
                    if headBuffer.count >= 64 {
                        headChecked = true
                        if let code = Self.failureCode(in: headBuffer, http: http, status: status) {
                            if Self.renewsSession(after: code) {
                                throw NASStreamError.server(code)
                            }
                            throw NASStreamError.serverMessage("服务端错误码 \(code)")
                        }
                    }
                }
                if bytesToSkip > 0 {
                    if Int64(chunk.count) <= bytesToSkip {
                        bytesToSkip -= Int64(chunk.count)
                        continue
                    }
                    let cut = Int(bytesToSkip)
                    chunk = chunk.subdata(in: cut..<chunk.count)
                    bytesToSkip = 0
                }
                guard !chunk.isEmpty else { continue }
                dataRequest!.respond(with: chunk)
                respondedBytes += Int64(chunk.count)
            case .done(let error):
                if !headChecked {
                    // 短响应（如 <64 字节的 JSON 错误信封）：在流结束前补一次识别。
                    headChecked = true
                    if let code = Self.failureCode(in: headBuffer, http: http, status: status) {
                        if Self.renewsSession(after: code) {
                            throw NASStreamError.server(code)
                        }
                        throw NASStreamError.serverMessage("服务端错误码 \(code)")
                    }
                }
                if let error = error as? URLError, error.code != .cancelled {
                    throw NASStreamError.unreachable(pb.url.host ?? "unknown")
                }
                if let error {
                    throw error
                }
                if respondedBytes == 0 {
                    throw NASStreamError.invalidResponse
                }
                request.finishLoading()
                return
            }
        }
        // 流在 done 前意外结束：按完成处理，避免播放器一直等待。
        if !request.isCancelled, !request.isFinished {
            request.finishLoading()
        }
    }

    // MARK: - 状态读写

    private func readPlayback() -> NASPlayback {
        lock.lock(); defer { lock.unlock() }
        return playback
    }

    private func writePlayback(_ value: NASPlayback) {
        lock.lock(); defer { lock.unlock() }
        playback = value
    }

    // MARK: - 静态判定

    /// URLRequest 不允许手动设置的逐跳头，避免警告与实际被系统覆盖。
    private static let forbiddenHeaders: Set<String> = [
        "content-length", "connection", "host", "proxy-authenticate",
        "proxy-authorization", "transfer-encoding", "accept-encoding"
    ]

    /// DSM 105/106/107/119/150、飞牛 99999/120001/401/403、Subsonic 认证类错误。
    /// 与 primuse `renewsSession(after:)` 对齐，补上换网络后常见的 107 / 150。
    private static func renewsSession(after code: Int) -> Bool {
        [105, 106, 107, 119, 150, 99999, 120001, 401, 403, 10, 40, 50].contains(code)
    }

    private static func failureCode(in data: Data, http: HTTPURLResponse?, status: Int) -> Int? {
        let mime = (http?.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        let declaresDocument = mime.contains("json") || mime.hasPrefix("text/") || mime.contains("html")
        let trimmed = data.prefix(64).drop { $0 == 0x20 || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D }
        let looksLikeDocument = trimmed.first.map { $0 == 0x7B || $0 == 0x22 } ?? false
        // 206 的中间 Range 本来就可能以 `{` 开头，只有声明为文档时才去解析。
        guard declaresDocument || (status != 206 && looksLikeDocument && data.count <= 64 * 1024),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        // DSM 信封 {success:false, error:{code}}
        if let success = json["success"] as? Bool, !success {
            return intValue((json["error"] as? [String: Any])?["code"]) ?? 100
        }
        // Subsonic 信封
        if let envelope = json["subsonic-response"] as? [String: Any],
           let statusText = envelope["status"] as? String,
           statusText.lowercased() != "ok" {
            return intValue((envelope["error"] as? [String: Any])?["code"]) ?? 100
        }
        // 飞牛 / 通用 code
        if let code = intValue(json["code"]), code != 0, code != 200, json["data"] == nil {
            return code
        }
        return nil
    }

    private static func totalLength(from http: HTTPURLResponse?) -> Int64? {
        guard let raw = http?.value(forHTTPHeaderField: "Content-Range"),
              let slash = raw.lastIndex(of: "/") else { return nil }
        let tail = String(raw[raw.index(after: slash)...]).trimmingCharacters(in: .whitespaces)
        return Int64(tail)
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let text = value as? String { return Int(text) }
        return nil
    }
}
