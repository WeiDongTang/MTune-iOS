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
    /// 缓存标识：nil 表示不缓存（如转码会话流或缓存关闭）；非 nil 时用其哈希做缓存文件名。
    private let cacheIdentifier: String?
    /// 缓存文件扩展名（用于落盘与命中判定）。
    private let cacheExtension: String
    /// 缓存索引元信息（写入完成后登记到 index.json，供缓存列表页展示/播放）。
    private let cacheTitle: String
    private let cacheArtist: String
    private let cacheAlbum: String
    private let cacheDuration: TimeInterval

    private var playback: NASPlayback
    private var invalidated = false
    private var lastErrorMessage: String?
    /// 播放诊断：AVPlayer 到底有没有发起数据请求、是否有请求仍在途。
    /// 看门狗据此区分「播放器没发请求」和「请求发出但服务端无响应」。
    private var requestStartedCount = 0
    private var inFlightCount = 0
    /// 在途流式会话，invalidate 时统一取消。同时强持有 delegate（URLSession 对
    /// delegate 是弱引用，若不另行持有，bridge 会被立即释放导致回调丢失）。
    private var activeSessions: [StreamSession] = []

    init(playback: NASPlayback,
         refresh: @escaping @MainActor () async throws -> NASPlayback,
         cacheIdentifier: String? = nil,
         cacheExtension: String = "mp3",
         cacheTitle: String = "",
         cacheArtist: String = "",
         cacheAlbum: String = "",
         cacheDuration: TimeInterval = 0) {
        let id = UUID().uuidString
        self.proxyURL = URL(string: "\(Self.scheme)://stream/\(id)")!
        self.playback = playback
        self.refresh = refresh
        self.cacheIdentifier = cacheIdentifier
        self.cacheExtension = cacheExtension
        self.cacheTitle = cacheTitle
        self.cacheArtist = cacheArtist
        self.cacheAlbum = cacheAlbum
        self.cacheDuration = cacheDuration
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

    /// 流式会话包装：同时持有 URLSession 与其 delegate，保证请求期间 delegate 存活。
    private final class StreamSession {
        let session: URLSession
        let bridge: StreamBridge

        init(session: URLSession, bridge: StreamBridge) {
            self.session = session
            self.bridge = bridge
        }

        func cancel() { session.invalidateAndCancel() }
    }

    func invalidate() {
        lock.lock()
        invalidated = true
        let sessions = activeSessions
        activeSessions = []
        lock.unlock()
        sessions.forEach { $0.cancel() }
    }

    deinit {
        lock.lock()
        let sessions = activeSessions
        activeSessions = []
        lock.unlock()
        sessions.forEach { $0.cancel() }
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

    private func makeStreamSession() -> (StreamSession, AsyncStream<StreamEvent>) {
        var continuation: AsyncStream<StreamEvent>.Continuation!
        let stream = AsyncStream<StreamEvent> { continuation = $0 }
        let bridge = StreamBridge(continuation: continuation!)
        let configuration = baseConfiguration.copy() as! URLSessionConfiguration
        let session = URLSession(configuration: configuration, delegate: bridge, delegateQueue: nil)
        let wrapped = StreamSession(session: session, bridge: bridge)
        lock.lock()
        activeSessions.append(wrapped)
        lock.unlock()
        return (wrapped, stream)
    }

    private func retireStreamSession(_ session: StreamSession) {
        lock.lock()
        activeSessions.removeAll { $0 === session }
        lock.unlock()
        session.cancel()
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
    ///
    /// 缓存策略（v2.1.1）：
    ///   * 若本地有该曲目的完整缓存，直接读本地文件交付（零流量），并刷新 LRU；
    ///   * 否则向 NAS 拉流，同时边下边存到缓存文件，写完标记「完整」。
    private func streamOnce(_ request: AVAssetResourceLoadingRequest) async throws {
        let pb = readPlayback()
        let dataRequest = request.dataRequest
        let offset = max(0, dataRequest?.requestedOffset ?? 0)

        // 缓存命中：整首已落盘，直接读本地，跳过网络。
        if let identifier = cacheIdentifier,
           let cached = NASMediaCache.shared.cachedFile(
               domain: .nas,
               key: NASMediaCache.cacheKey(identifier),
               ext: cacheExtension) {
            try await serveCachedFile(cached, request: request, offset: offset)
            return
        }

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

        // 边下边写缓存：仅「真实数据请求」且从头开始时（探测请求 dataRequest==nil
        // 不落盘，否则探测 writer 会删掉并发数据请求正在写的文件）。
        let shouldCache = cacheIdentifier != nil && dataRequest != nil && offset == 0
        let writer = shouldCache
            ? NASMediaCache.shared.writer(
                domain: .nas,
                key: NASMediaCache.cacheKey(cacheIdentifier!),
                ext: cacheExtension)
            : nil

        let (session, stream) = makeStreamSession()
        // 无论正常结束还是抛错，都要把这条流式会话收掉。
        defer { retireStreamSession(session) }
        let task = session.session.dataTask(with: urlRequest)
        task.resume()

        guard !request.isCancelled, !request.isFinished else {
            writer?.discard()
            return
        }

        // 状态：首个事件必须是 response（拿到 HTTP 状态码与元信息），之后才处理数据。
        var sawResponse = false
        var http: HTTPURLResponse?
        var status = 200
        var rangeSupported = false
        var contentType: String = "audio/mpeg"
        var totalLength: Int64?
        // 服务端忽略 Range 回整份文件时，先丢弃 offset 之前的部分再交付。
        var bytesToSkip: Int64 = 0
        // 错误体识别缓冲：前 64 字节如果是 JSON/HTML 错误信封就不当音频交付。
        var headBuffer = Data()
        var headChecked = false
        var respondedBytes: Int64 = 0

        for await event in stream {
            if request.isCancelled || request.isFinished || isInvalidated() {
                writer?.discard()
                return
            }
            switch event {
            case .response(let rawResponse):
                guard !sawResponse else { continue }
                sawResponse = true
                guard let response = rawResponse as? HTTPURLResponse else {
                    writer?.discard()
                    throw NASStreamError.invalidResponse
                }
                http = response
                status = response.statusCode
                if status >= 400 {
                    writer?.discard()
                    throw NASStreamError.http(status)
                }
                rangeSupported = status == 206
                totalLength = Self.totalLength(from: response)
                    ?? (response.expectedContentLength > 0 ? Int64(response.expectedContentLength) : nil)
                let mime = response.value(forHTTPHeaderField: "Content-Type")
                contentType = pb.contentTypeHint
                    ?? NASAudioFormat.uti(fileExtension: pb.fileExtension, mime: mime)
                if let info = request.contentInformationRequest {
                    info.contentType = contentType
                    if let totalLength { info.contentLength = max(1, totalLength) }
                    info.isByteRangeAccessSupported = rangeSupported
                }
                // 探测请求（只问元数据）：拿到响应头即可收尾。
                if dataRequest == nil {
                    writer?.discard()
                    request.finishLoading()
                    return
                }
                bytesToSkip = (status == 200 && offset > 0) ? offset : 0

            case .data(var chunk):
                guard sawResponse else { continue }
                if !headChecked {
                    headBuffer.append(chunk.prefix(64))
                    if headBuffer.count >= 64 {
                        headChecked = true
                        if let code = Self.failureCode(in: headBuffer, http: http, status: status) {
                            writer?.discard()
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
                // 边下边存（只写跳过 offset 后的有效音频字节）。
                writer?.write(chunk)

            case .done(let error):
                if !headChecked {
                    // 短响应（如 <64 字节的 JSON 错误信封）：在流结束前补一次识别。
                    headChecked = true
                    if let code = Self.failureCode(in: headBuffer, http: http, status: status) {
                        writer?.discard()
                        if Self.renewsSession(after: code) {
                            throw NASStreamError.server(code)
                        }
                        throw NASStreamError.serverMessage("服务端错误码 \(code)")
                    }
                }
                if let error = error as? URLError, error.code != URLError.Code.cancelled {
                    writer?.discard()
                    throw NASStreamError.unreachable(pb.url.host ?? "unknown")
                }
                if let error {
                    writer?.discard()
                    throw error
                }
                if respondedBytes == 0 {
                    writer?.discard()
                    throw NASStreamError.invalidResponse
                }
                // 完整落盘：关句柄 + 写「完整」标记，再登记索引（带最终大小）。
                finishCache(writer: writer)
                request.finishLoading()
                return
            }
        }
        // 流在 done 前意外结束：按完成处理，避免播放器一直等待。
        finishCache(writer: writer)
        if !request.isCancelled, !request.isFinished {
            request.finishLoading()
        }
    }

    /// 缓存写满：先 markComplete（flush + 关句柄 + 写 .done），拿到最终大小后登记索引，
    /// 最后触发上限淘汰。保证「只有真正写完整、有 .done 标记的才登记为缓存」。
    private func finishCache(writer: CacheWriter?) {
        guard let identifier = cacheIdentifier, let writer else { return }
        writer.addFinishHandler { [weak self] finalSize in
            guard let self, finalSize > 0 else { return }
            self.recordCacheEntry(sizeBytes: finalSize)
            NASMediaCache.shared.evictIfNeeded(limit: NASMediaCache.shared.currentLimit)
        }
        writer.markComplete()
    }

    /// 缓存写满后登记索引元信息（供缓存列表页查看 / 播放 / 单独删除）。
    private func recordCacheEntry(sizeBytes: Int64) {
        guard let identifier = cacheIdentifier else { return }
        NASMediaCache.shared.recordEntry(
            identifier: identifier, domain: .nas,
            title: cacheTitle.isEmpty ? "未命名" : cacheTitle,
            artist: cacheArtist, album: cacheAlbum,
            duration: cacheDuration,
            sourceRaw: "netease", fee: 0,
            ext: cacheExtension, sizeBytes: sizeBytes)
    }

    /// 从本地缓存文件流式交付（命中缓存时使用），支持 Range。
    private func serveCachedFile(_ fileURL: URL, request: AVAssetResourceLoadingRequest, offset: Int64) async throws {
        NASMediaCache.shared.touch(fileURL)
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
            throw NASStreamError.invalidResponse
        }
        defer { try? handle.close() }

        let fileSize = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        let totalLength = fileSize
        let dataRequest = request.dataRequest

        // 回填元信息。
        if let info = request.contentInformationRequest {
            info.contentType = NASAudioFormat.uti(fileExtension: cacheExtension, mime: nil)
            info.contentLength = max(1, totalLength)
            info.isByteRangeAccessSupported = true
        }
        // 探测请求（只问元数据）。
        if dataRequest == nil {
            request.finishLoading()
            return
        }

        let requestedLength = dataRequest!.requestsAllDataToEndOfResource
            ? totalLength - offset
            : Int64(dataRequest!.requestedLength)
        let end = min(totalLength, offset + max(0, requestedLength))

        // 逐块读本地文件交付。
        try handle.seek(toOffset: UInt64(offset))
        var pos = offset
        let chunkSize: Int64 = 256 * 1024
        while pos < end {
            if request.isCancelled || request.isFinished { return }
            let remaining = end - pos
            let readLen = min(chunkSize, remaining)
            if let data = try? handle.read(upToCount: Int(readLen)), !data.isEmpty {
                dataRequest!.respond(with: data)
                pos += Int64(data.count)
            } else {
                break
            }
        }
        request.finishLoading()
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
