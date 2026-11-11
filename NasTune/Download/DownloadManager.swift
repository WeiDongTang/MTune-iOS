import Foundation

// MARK: - 下载管理器
/// 两类音源均可下载、音质可选；落点二选一：App 沙盒 / 直接回写群晖。
/// 后台 session + 进度回调 + 直链过期自动重新解析 + 元数据补写 + 归档后重扫索引。
/// 合规：第三方内容默认需首次显式确认（SettingsStore.thirdPartyDownloadConfirmed），
///      AppStore target 由编译条件彻底移除第三方模块。
final class DownloadManager: NSObject, ObservableObject, URLSessionDownloadDelegate {

    // MARK: 对外状态（只在主线程写 @Published）
    @Published private(set) var tasks: [DownloadTask] = []
    @Published var rightsConfirmed: Bool = false
    @Published private(set) var lastArchiveNotice: String?

    private struct Pending {
        var taskID: String
        var track: Track
        var playback: ResolvedPlayback
        var destination: DownloadDestination
    }

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: "cn.nastune.download")
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        config.allowsCellularAccess = true
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    private var store: [String: DownloadTask] = [:]
    private var pending: [Int: Pending] = [:]
    private let lock = NSLock()

    // MARK: - 启动
    func start(track: Track, quality: MusicQuality, destination: DownloadDestination) async {
        guard canDownload(track: track) else { return }
        let id = "\(track.id):\(quality.rawValue)"
        if let existing = self.task(withID: id), existing.state == .downloading { return }

        var task = DownloadTask(trackID: track.id, title: track.title, quality: quality,
                                destination: destination, state: .queued, progress: 0,
                                writtenBytes: 0, totalBytes: 0, retryCount: 0, errorMessage: nil)
        if let existing = self.task(withID: id) { task.retryCount = existing.retryCount }
        update(task)
        await launch(track: track, task: task)
    }

    func cancel(trackID: String, quality: MusicQuality) {
        let id = "\(trackID):\(quality.rawValue)"
        guard var task = self.task(withID: id) else { return }
        task.state = .notDownloaded
        task.errorMessage = nil
        task.progress = 0
        update(task)
    }

    func retry(track: Track, quality: MusicQuality, destination: DownloadDestination) async {
        let id = "\(track.id):\(quality.rawValue)"
        var task = self.task(withID: id) ?? DownloadTask(
            trackID: track.id, title: track.title, quality: quality, destination: destination,
            state: .queued, progress: 0, writtenBytes: 0, totalBytes: 0,
            retryCount: 0, errorMessage: nil)
        task.state = .queued
        task.errorMessage = "直链已过期，正在重新解析…"
        update(task)
        await launch(track: track, task: task)
    }

    // MARK: - 解析 + 发起下载
    private func launch(track: Track, task: DownloadTask) async {
        do {
            let playback = try await AppServices.shared.downloadResolver.prepare(
                track: track, quality: task.quality
            )
            var running = task
            running.state = .downloading
            running.errorMessage = nil
            update(running)

            var request = URLRequest(url: playback.url)
            request.timeoutInterval = 60
            for (key, value) in playback.headers {
                request.setValue(value, forHTTPHeaderField: key)
            }
            let downloadTask = session.downloadTask(with: request)
            withLock {
                pending[downloadTask.taskIdentifier] = Pending(
                    taskID: task.id, track: track, playback: playback,
                    destination: task.destination
                )
            }
            downloadTask.resume()
        } catch {
            var failed = task
            failed.state = .failed
            failed.errorMessage = error.localizedDescription
            update(failed)
        }
    }

    private func canDownload(track: Track) -> Bool {
        guard track.ref.capabilities.canDownload else { return false }
        if track.sourceID.isOwned { return true }
        return rightsConfirmed
    }

    // MARK: - URLSessionDownloadDelegate
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let p = withLock({ pending[downloadTask.taskIdentifier] }),
              var task = self.task(withID: p.taskID) else { return }
        task.state = .downloading
        task.writtenBytes = totalBytesWritten
        task.totalBytes = totalBytesExpectedToWrite
        task.progress = totalBytesExpectedToWrite > 0
            ? min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
            : 0
        update(task)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard let p = withLock({ pending[downloadTask.taskIdentifier] }) else { return }
        guard Self.looksLikeAudio(location) else {
            markFailed(taskID: p.taskID, message: "下载内容不是有效音频（可能拿到错误页或试听片段）")
            return
        }

        // location 只在回调期间有效，先复制出来
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("nt-\(UUID().uuidString)")
        do {
            try FileManager.default.copyItem(at: location, to: staging)
        } catch {
            markFailed(taskID: p.taskID, message: error.localizedDescription)
            return
        }

        Task { [weak self] in
            await self?.finalize(staging: staging, pending: p)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error = error else { return }
        guard let p = withLock({ pending[task.taskIdentifier] }),
              var current = self.task(withID: p.taskID) else { return }
        // 直链过期 / 429 / 403 都可能表现为传输错误：重新解析，绝不复用旧 URL
        if current.retryCount < 3 {
            current.retryCount += 1
            current.state = .queued
            current.errorMessage = "正在重新解析直链…（第 \(current.retryCount) 次）"
            update(current)
            Task { [weak self] in
                await self?.retry(track: p.track, quality: current.quality,
                                  destination: current.destination)
            }
        } else {
            current.state = .failed
            current.errorMessage = error.localizedDescription
            update(current)
        }
    }

    // MARK: - 落点：本机 / 群晖
    private func finalize(staging: URL, pending p: Pending) async {
        guard var task = self.task(withID: p.taskID) else { return }
        do {
            let artwork = await ArtworkCache.shared.data(for: p.track)
            try MetadataWriter.write(track: p.track, quality: task.quality,
                                     to: staging, artwork: artwork)
            let filename = MetadataWriter.filename(for: p.track, quality: task.quality)

            switch p.destination {
            case .appSandbox:
                let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("Downloads", isDirectory: true)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let target = dir.appendingPathComponent(filename)
                if FileManager.default.fileExists(atPath: target.path) {
                    try FileManager.default.removeItem(at: target)
                }
                try FileManager.default.moveItem(at: staging, to: target)
                task.state = .finished

            case .synologyNAS:
                let data = try Data(contentsOf: staging, options: .mappedIfSafe)
                let folder = AppServices.shared.synologyClient.config.downloadFolder
                let remote = "\(folder)/\(filename)"
                // 官方 SYNO.FileStation.Upload（multipart，二进制为最后一个 part）；
                // overwrite=false：重名走重复扫描，绝不静默覆盖
                try await AppServices.shared.synologyClient.upload(
                    data: data, to: remote, overwrite: false
                )
                // 上传后重扫目标目录 → App 自建索引立即可见（绕开 Audio Station 不自动索引）
                _ = try? await AppServices.shared.synologyLibrary.refresh(folder: folder)
                task.state = .archivedToNAS
                setNotice("已归档到群晖；Audio Station 索引需手动重建，App 内已可播放")
                try? FileManager.default.removeItem(at: staging)
            }

            task.progress = 1
            task.errorMessage = nil
            update(task)
            NotificationCenter.default.post(name: .ntDownloadsChanged, object: nil)
        } catch {
            task.state = .failed
            task.errorMessage = error.localizedDescription
            update(task)
        }
    }

    // MARK: - 工具
    private static func looksLikeAudio(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let head: Data
        do { head = (try handle.read(upToCount: 16)) ?? Data() }
        catch { return false }
        guard head.count >= 4 else { return false }
        let prefix = String(data: head.prefix(4), encoding: .ascii) ?? ""
        if ["ID3", "fLaC", "OggS", "RIFF", "MThd"].contains(where: { prefix.hasPrefix($0) }) {
            return true
        }
        if head[0] == 0xFF && (head[1] & 0xE0) == 0xE0 { return true }   // MP3 frame sync
        if head.count >= 8,
           String(data: head[4..<8], encoding: .ascii) == "ftyp" { return true }  // M4A / MP4
        return false
    }

    private func markFailed(taskID: String, message: String) {
        guard var task = self.task(withID: taskID) else { return }
        task.state = .failed
        task.errorMessage = message
        update(task)
    }

    private func task(withID id: String) -> DownloadTask? {
        lock.lock(); defer { lock.unlock() }
        return store[id]
    }

    private func update(_ task: DownloadTask) {
        lock.lock()
        store[task.id] = task
        let snapshot = Array(store.values).sorted { $0.title < $1.title }
        lock.unlock()
        DispatchQueue.main.async { [weak self] in self?.tasks = snapshot }
    }

    private func setNotice(_ text: String) {
        DispatchQueue.main.async { [weak self] in self?.lastArchiveNotice = text }
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body()
    }
}

extension Notification.Name {
    static let ntDownloadsChanged = Notification.Name("nt.downloads.changed")
    static let ntLibraryUpdated   = Notification.Name("nt.library.updated")
}
