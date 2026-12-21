import Foundation
import AVFoundation

// MARK: - 在线音源「播放即缓存」加载器（v2.1.1）
/// 与 NASStreamLoader 同构：把在线直链包装成自定义 scheme，由本类用 URLSession
/// 带原请求头自行取流，AVPlayer 走 resourceLoader 拿到数据。
/// 额外承担「播放即缓存」：
///   * 命中本地完整缓存 → 直接读文件交付（零流量，且绕过原直链的时效 token）；
///   * 未命中 → 向源拉流，边下边存，写完标记「完整」。
///
/// 与 NASStreamLoader 的区别：不参与 NAS 会话重登逻辑；headers 由调用方一次性传入；
/// 缓存域为 .online。音质 = 播放音质（缓存的就是喂给播放器的字节流）。

final class OnlineStreamLoader: NSObject, AVAssetResourceLoaderDelegate {

    static let scheme = "mtuneonline"

    let proxyURL: URL
    let loaderQueue = DispatchQueue(label: "cn.mtune.online.resource", qos: .userInitiated)

    private let sourceURL: URL
    private let headers: [String: String]
    private let cacheIdentifier: String
    private let cacheExtension: String
    private let cacheTitle: String
    private let cacheArtist: String
    private let cacheAlbum: String
    private let cacheDuration: TimeInterval
    private let cacheSourceRaw: String
    private let cacheFee: Int
    private let lock = NSLock()

    private var invalidated = false
    private var lastErrorMessage: String?
    private var activeSessions: [StreamSession] = []

    init(sourceURL: URL,
         headers: [String: String],
         cacheIdentifier: String,
         cacheExtension: String,
         cacheTitle: String = "",
         cacheArtist: String = "",
         cacheAlbum: String = "",
         cacheDuration: TimeInterval = 0,
         cacheSourceRaw: String = "netease",
         cacheFee: Int = 0) {
        let id = UUID().uuidString
        self.proxyURL = URL(string: "\(Self.scheme)://stream/\(id)")!
        self.sourceURL = sourceURL
        self.headers = headers
        self.cacheIdentifier = cacheIdentifier
        self.cacheExtension = cacheExtension
        self.cacheTitle = cacheTitle
        self.cacheArtist = cacheArtist
        self.cacheAlbum = cacheAlbum
        self.cacheDuration = cacheDuration
        self.cacheSourceRaw = cacheSourceRaw
        self.cacheFee = cacheFee
        super.init()
    }

    private final class StreamSession {
        let session: URLSession
        let bridge: StreamBridge
        init(session: URLSession, bridge: StreamBridge) {
            self.session = session
            self.bridge = bridge
        }
        func cancel() { session.invalidateAndCancel() }
    }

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
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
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
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 600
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

    func lastError() -> String? {
        lock.lock(); defer { lock.unlock() }
        return lastErrorMessage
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

    private func fulfill(_ request: AVAssetResourceLoadingRequest) async {
        guard !request.isCancelled, !request.isFinished, !isInvalidated() else { return }
        do {
            try await streamOnce(request)
        } catch {
            guard !request.isCancelled, !request.isFinished else { return }
            recordError(error.localizedDescription)
            request.finishLoading(with: error)
        }
    }

    private func streamOnce(_ request: AVAssetResourceLoadingRequest) async throws {
        let dataRequest = request.dataRequest
        let offset = max(0, dataRequest?.requestedOffset ?? 0)

        // 缓存命中：整首已落盘。
        if let cached = NASMediaCache.shared.cachedFile(
            domain: .online,
            key: NASMediaCache.cacheKey(cacheIdentifier),
            ext: cacheExtension) {
            try await serveCachedFile(cached, request: request, offset: offset)
            return
        }

        // Range 头。
        let rangeHeader: String
        if dataRequest == nil {
            rangeHeader = "bytes=0-0"
        } else if dataRequest!.requestsAllDataToEndOfResource {
            rangeHeader = "bytes=\(offset)-"
        } else {
            let length = Int64(max(1, dataRequest!.requestedLength))
            rangeHeader = "bytes=\(offset)-\(offset + length - 1)"
        }

        var urlRequest = URLRequest(url: sourceURL)
        urlRequest.cachePolicy = .reloadIgnoringLocalCacheData
        for (field, value) in headers {
            urlRequest.setValue(value, forHTTPHeaderField: field)
        }
        urlRequest.setValue(rangeHeader, forHTTPHeaderField: "Range")
        urlRequest.setValue("identity", forHTTPHeaderField: "Accept-Encoding")

        // 边下边写（仅真实数据请求且从头开始；探测请求不落盘）。
        let shouldCache = dataRequest != nil && offset == 0
        let writer = shouldCache
            ? NASMediaCache.shared.writer(
                domain: .online,
                key: NASMediaCache.cacheKey(cacheIdentifier),
                ext: cacheExtension)
            : nil

        let (session, stream) = makeStreamSession()
        defer { retireStreamSession(session) }
        let task = session.session.dataTask(with: urlRequest)
        task.resume()

        guard !request.isCancelled, !request.isFinished else {
            writer?.discard()
            return
        }

        var sawResponse = false
        var http: HTTPURLResponse?
        var status = 200
        var rangeSupported = false
        var contentType = "audio/mpeg"
        var totalLength: Int64?
        var bytesToSkip: Int64 = 0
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
                totalLength = parseTotalLength(from: response)
                    ?? (response.expectedContentLength > 0 ? Int64(response.expectedContentLength) : nil)
                let mime = response.value(forHTTPHeaderField: "Content-Type")
                contentType = NASAudioFormat.uti(fileExtension: cacheExtension, mime: mime)
                if let info = request.contentInformationRequest {
                    info.contentType = contentType
                    if let totalLength { info.contentLength = max(1, totalLength) }
                    info.isByteRangeAccessSupported = rangeSupported
                }
                if dataRequest == nil {
                    writer?.discard()
                    request.finishLoading()
                    return
                }
                bytesToSkip = (status == 200 && offset > 0) ? offset : 0

            case .data(var chunk):
                guard sawResponse else { continue }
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
                writer?.write(chunk)

            case .done(let error):
                if let error = error as? URLError, error.code != URLError.Code.cancelled {
                    writer?.discard()
                    throw NASStreamError.unreachable(sourceURL.host ?? "unknown")
                }
                if let error {
                    writer?.discard()
                    throw error
                }
                if respondedBytes == 0 {
                    writer?.discard()
                    throw NASStreamError.invalidResponse
                }
                finishCache(writer: writer)
                request.finishLoading()
                return
            }
        }
        finishCache(writer: writer)
        if !request.isCancelled, !request.isFinished {
            request.finishLoading()
        }
    }

    private func finishCache(writer: CacheWriter?) {
        guard let writer else { return }
        writer.addFinishHandler { [weak self] finalSize in
            guard let self, finalSize > 0 else { return }
            self.recordCacheEntry(sizeBytes: finalSize)
            NASMediaCache.shared.evictIfNeeded(limit: NASMediaCache.shared.currentLimit)
        }
        writer.markComplete()
    }

    private func recordCacheEntry(sizeBytes: Int64) {
        NASMediaCache.shared.recordEntry(
            identifier: cacheIdentifier, domain: .online,
            title: cacheTitle.isEmpty ? "未命名" : cacheTitle,
            artist: cacheArtist, album: cacheAlbum,
            duration: cacheDuration,
            sourceRaw: cacheSourceRaw, fee: cacheFee,
            ext: cacheExtension, sizeBytes: sizeBytes)
    }

    private func serveCachedFile(_ fileURL: URL, request: AVAssetResourceLoadingRequest, offset: Int64) async throws {
        NASMediaCache.shared.touch(fileURL)
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
            throw NASStreamError.invalidResponse
        }
        defer { try? handle.close() }

        let fileSize = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        let totalLength = fileSize
        let dataRequest = request.dataRequest

        if let info = request.contentInformationRequest {
            info.contentType = NASAudioFormat.uti(fileExtension: cacheExtension, mime: nil)
            info.contentLength = max(1, totalLength)
            info.isByteRangeAccessSupported = true
        }
        if dataRequest == nil {
            request.finishLoading()
            return
        }

        let requestedLength = dataRequest!.requestsAllDataToEndOfResource
            ? totalLength - offset
            : Int64(dataRequest!.requestedLength)
        let end = min(totalLength, offset + max(0, requestedLength))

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

    private func parseTotalLength(from http: HTTPURLResponse?) -> Int64? {
        guard let raw = http?.value(forHTTPHeaderField: "Content-Range"),
              let slash = raw.lastIndex(of: "/") else { return nil }
        let tail = String(raw[raw.index(after: slash)...]).trimmingCharacters(in: .whitespaces)
        return Int64(tail)
    }
}
