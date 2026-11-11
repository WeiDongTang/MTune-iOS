import Foundation
import AVFoundation

// MARK: - AVAssetResourceLoader 鉴权注入
/// 让群晖 FLAC（WebDAV Basic Auth）、第三方带 Referer 的直链、离线文件
/// 在进入 AVQueuePlayer 时都呈现为同一种 AVPlayerItem。
final class AuthResourceLoader: NSObject, AVAssetResourceLoaderDelegate {

    static let scheme = "nastune"

    private let originalURL: URL
    private let headers: [String: String]
    private var session: URLSession?
    private var pending: [AVAssetResourceLoadingRequest: URLSessionDataTask] = [:]
    private let lock = NSLock()

    init(url: URL, headers: [String: String]) {
        self.originalURL = url
        self.headers = headers
        super.init()
    }

    /// 把任意 http(s)/file URL 包装成自定义 scheme，触发 resourceLoader 回调
    func makeAsset() -> AVURLAsset {
        var comps = URLComponents(url: originalURL, resolvingAgainstBaseURL: false)
        let originalScheme = comps?.scheme
        comps?.scheme = Self.scheme
        // 在 host 前保留原 scheme 信息，回调时还原
        if let u = comps?.url {
            let asset = AVURLAsset(url: u)
            asset.resourceLoader.setDelegate(self, queue: DispatchQueue(label: "cn.nastune.resourceloader"))
            _ = originalScheme
            return asset
        }
        return AVURLAsset(url: originalURL)
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        guard let redirected = loadingRequest.request.url,
              var comps = URLComponents(url: redirected, resolvingAgainstBaseURL: false) else {
            return false
        }
        // 还原为 http(s) 或 file
        let realScheme = originalURL.scheme ?? "https"
        comps.scheme = realScheme
        guard let realURL = comps.url else { return false }

        var request = URLRequest(url: realURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }

        if let dataRequest = loadingRequest.dataRequest {
            // requestsAllDataToEndOfFile 在 iOS 的 AVAssetResourceLoadingDataRequest 上不可用。
            // requestedLength == Int.max 表示「读到文件末尾」，此时用开放式 Range 避免整数溢出。
            let offset = Int64(dataRequest.requestedOffset)
            let length = dataRequest.requestedLength
            if offset > 0 {
                if length == Int.max || length <= 0 {
                    request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
                } else {
                    let end = offset + Int64(length) - 1
                    request.setValue("bytes=\(offset)-\(end)", forHTTPHeaderField: "Range")
                }
            }
        }

        let config = URLSessionConfiguration.default
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        self.session = session

        let task = session.dataTask(with: request)
        lock.lock()
        pending[loadingRequest] = task
        lock.unlock()
        task.resume()
        return true
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        didCancel loadingRequest: AVAssetResourceLoadingRequest
    ) {
        lock.lock(); defer { lock.unlock() }
        pending.removeValue(forKey: loadingRequest)?.cancel()
    }
}

extension AuthResourceLoader: URLSessionDataDelegate {

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        lock.lock()
        let targets = pending.filter { $0.value === dataTask }.map { $0.key }
        lock.unlock()

        // v2.4：403 / 404 等错误响应不能当音频喂给 AVFoundation，
        // 否则播放器会长时间卡在「缓冲中」而不报错。
        if let http = response as? HTTPURLResponse,
           !(200..<300).contains(http.statusCode) {
            lock.lock()
            for key in targets { pending.removeValue(forKey: key) }
            lock.unlock()
            let error = NSError(
                domain: "cn.nastune.resourceloader", code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey:
                    "音频直链返回 HTTP \(http.statusCode)（签名可能已过期）"])
            for loadingRequest in targets { loadingRequest.finishLoading(with: error) }
            completionHandler(.cancel)
            return
        }

        for loadingRequest in targets {
            if let http = response as? HTTPURLResponse {
                let info = loadingRequest.contentInformationRequest
                info?.contentType = http.mimeType ?? "audio/mpeg"
                info?.contentLength = response.expectedContentLength
                info?.isByteRangeAccessSupported = true
            } else {
                loadingRequest.contentInformationRequest?.contentType = "audio/mpeg"
            }
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        let targets = pending.filter { $0.value === dataTask }.map { $0.key }
        lock.unlock()
        for loadingRequest in targets {
            loadingRequest.dataRequest?.respond(with: data)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let targets = pending.filter { $0.value === task }.map { $0.key }
        for key in targets { pending.removeValue(forKey: key) }
        lock.unlock()
        for loadingRequest in targets {
            if let error = error {
                loadingRequest.finishLoading(with: error)
            } else {
                loadingRequest.finishLoading()
            }
        }
    }
}
