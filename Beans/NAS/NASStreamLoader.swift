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
            return "无法连接 NAS（\(host)）。请检查外网端口映射：Audio Station 需映射 5001，WebDAV 需映射 5006，并确认 DDNS 解析与网络可达"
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
final class NASStreamLoader: NSObject, AVAssetResourceLoaderDelegate {

    /// 自定义 scheme：只要不是 http/https/file，AVFoundation 就会走 resourceLoader。
    static let scheme = "mtunenas"

    let proxyURL: URL
    let loaderQueue = DispatchQueue(label: "cn.mtune.nas.resource", qos: .userInitiated)

    private let refresh: @MainActor () async throws -> NASPlayback
    private let session: URLSession
    private let lock = NSLock()

    private var playback: NASPlayback
    private var probe: Probe?
    private var invalidated = false
    private var lastErrorMessage: String?
    /// 播放诊断：AVPlayer 到底有没有发起数据请求、是否有请求仍在途。
    /// 看门狗据此区分「播放器没发请求」和「请求发出但服务端无响应」。
    private var requestStartedCount = 0
    private var inFlightCount = 0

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
        self.session = URLSession(configuration: configuration)
        super.init()
    }

    func invalidate() {
        lock.lock()
        invalidated = true
        lock.unlock()
        session.invalidateAndCancel()
    }

    deinit { session.invalidateAndCancel() }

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

    // MARK: - 请求填充

    private struct Probe {
        let totalLength: Int64
        let contentType: String
        let rangeSupported: Bool
    }

    private struct Chunk {
        let data: Data
        let totalLength: Int64
        let contentType: String
        let rangeSupported: Bool
    }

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
            let chunk = try await load(request)
            guard !request.isCancelled, !request.isFinished, !isInvalidated() else { return }
            if let info = request.contentInformationRequest {
                info.contentType = chunk.contentType
                info.contentLength = chunk.totalLength
                info.isByteRangeAccessSupported = chunk.rangeSupported
            }
            if let dataRequest = request.dataRequest, !chunk.data.isEmpty {
                dataRequest.respond(with: chunk.data)
            }
            request.finishLoading()
        } catch {
            guard !request.isCancelled, !request.isFinished else { return }
            let message = error.localizedDescription
            recordError(message)
            request.finishLoading(with: error)
        }
    }

    private func load(_ request: AVAssetResourceLoadingRequest) async throws -> Chunk {
        let info = try await ensureProbe()
        guard let dataRequest = request.dataRequest else {
            // AVFoundation 探测阶段只问 contentInformationRequest。
            return Chunk(data: Data(), totalLength: info.totalLength,
                         contentType: info.contentType, rangeSupported: info.rangeSupported)
        }

        let offset = max(0, dataRequest.requestedOffset)
        let length: Int64
        if dataRequest.requestsAllDataToEndOfResource {
            length = max(1, info.totalLength - offset)
        } else {
            length = Int64(max(1, dataRequest.requestedLength))
        }
        let end = offset + length - 1

        let (data, _, status) = try await perform(range: offset...end, allowRefresh: true)
        if status == 200 && !info.rangeSupported {
            // 服务端忽略 Range 回了整份文件，裁掉 requestedOffset 之前的部分再交付。
            let start = Int(min(offset, Int64(data.count)))
            let slice = start == 0 ? data : Data(data.dropFirst(start))
            return Chunk(data: slice, totalLength: info.totalLength,
                         contentType: info.contentType, rangeSupported: false)
        }
        return Chunk(data: data, totalLength: info.totalLength,
                     contentType: info.contentType, rangeSupported: info.rangeSupported)
    }

    /// 首次请求带 `Range: bytes=0-0` 探测总长度 / MIME / 是否支持 Range，结果缓存。
    private func ensureProbe() async throws -> Probe {
        if let cached = readProbe() { return cached }
        let pb = readPlayback()
        let (data, http, status) = try await perform(range: 0...0, allowRefresh: true)
        let rangeSupported = status == 206
        var totalLength: Int64
        if rangeSupported, let total = Self.totalLength(from: http), total > 1 {
            totalLength = total
        } else {
            let expected = http?.expectedContentLength ?? -1
            totalLength = expected > 1 ? expected : Int64(data.count)
        }
        if totalLength <= 1 {
            // 少数服务端回 206 却不给 Content-Range：再发一次 HEAD 拿总长度。
            // 否则 contentLength 会被填成 1，AVPlayer 会「播一下就结束」。
            var head = URLRequest(url: pb.url)
            head.httpMethod = "HEAD"
            head.timeoutInterval = 20
            for (field, value) in pb.headers where !Self.forbiddenHeaders.contains(field.lowercased()) {
                head.setValue(value, forHTTPHeaderField: field)
            }
            if let (_, response) = try? await session.data(for: head),
               let headHTTP = response as? HTTPURLResponse,
               headHTTP.expectedContentLength > 1 {
                totalLength = headHTTP.expectedContentLength
            }
        }
        guard totalLength > 1 else { throw NASStreamError.invalidResponse }
        let mime = http?.value(forHTTPHeaderField: "Content-Type")
        let contentType = pb.contentTypeHint
            ?? NASAudioFormat.uti(fileExtension: pb.fileExtension, mime: mime)
        let value = Probe(totalLength: max(1, totalLength),
                          contentType: contentType,
                          rangeSupported: rangeSupported)
        writeProbe(value)
        return value
    }

    /// 执行一次带鉴权头的 Range 请求；遇到会话类错误码时重新解析地址再重试一次。
    private func perform(range: ClosedRange<Int64>, allowRefresh: Bool) async throws -> (Data, HTTPURLResponse?, Int) {
        let pb = readPlayback()
        do {
            return try await rawRequest(playback: pb, range: range)
        } catch NASStreamError.server(let code) where allowRefresh && Self.renewsSession(after: code) {
            let fresh = try await refresh()
            writePlayback(fresh)
            writeProbe(nil)
            return try await rawRequest(playback: fresh, range: range)
        }
    }

    private func rawRequest(playback pb: NASPlayback,
                            range: ClosedRange<Int64>) async throws -> (Data, HTTPURLResponse?, Int) {
        var request = URLRequest(url: pb.url)
        request.timeoutInterval = 60
        request.cachePolicy = .reloadIgnoringLocalCacheData
        for (field, value) in pb.headers where !Self.forbiddenHeaders.contains(field.lowercased()) {
            request.setValue(value, forHTTPHeaderField: field)
        }
        request.setValue("bytes=\(range.lowerBound)-\(range.upperBound)", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("MTune/3.3 (iOS)", forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let urlError as URLError where urlError.code != .cancelled {
            // 连接超时 / 无法连接 / 网络中断等底层错误，转成带端口映射提示的友好文案，
            // 让 UI 明确告诉用户「外网 5006 未映射」这类根因，而不是一句无信息量的「加载失败」。
            throw NASStreamError.unreachable(pb.url.host ?? "unknown")
        }
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 200
        if status >= 400 { throw NASStreamError.http(status) }
        // 二进制端点在会话失效 / 权限不足时会回 HTTP 200 + JSON（或 HTML）错误体，
        // 直接交给 AVPlayer 只会得到一句无信息量的「加载失败」（primuse failureEnvelope）。
        if let code = Self.failureCode(in: data, http: http, status: status) {
            if Self.renewsSession(after: code) {
                throw NASStreamError.server(code)
            }
            throw NASStreamError.serverMessage("服务端错误码 \(code)")
        }
        return (data, http, status)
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

    private func readProbe() -> Probe? {
        lock.lock(); defer { lock.unlock() }
        return probe
    }

    private func writeProbe(_ value: Probe?) {
        lock.lock(); defer { lock.unlock() }
        probe = value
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
