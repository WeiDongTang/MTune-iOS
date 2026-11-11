import Foundation
import AVFoundation
import Combine
import UIKit

// MARK: - 播放引擎（双源协调的第三层）
/// 两类音源解析后都变成同一种 AVPlayerItem 进入 AVQueuePlayer：
/// 群晖 FLAC(WebDAV Basic Auth) / 第三方带 Referer 的直链 / 离线文件走同一路径。
/// 使用 iOS 16 可用 API，不依赖 SwiftData / @Observable。
@MainActor
final class PlayerEngine: ObservableObject {

    // MARK: 对外状态
    @Published private(set) var queue: [Track] = []
    @Published private(set) var currentIndex: Int = 0
    @Published private(set) var isPlaying: Bool = false
    @Published private(set) var currentTime: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var resolution: ResolutionState = .idle
    @Published private(set) var quality: MusicQuality = .flac
    @Published var isNowPlayingPresented: Bool = false
    @Published var isQueuePresented: Bool = false

    var current: Track? {
        guard queue.indices.contains(currentIndex) else { return nil }
        return queue[currentIndex]
    }

    var progress: Double {
        guard duration > 0 else { return 0 }
        return min(1, max(0, currentTime / duration))
    }

    // MARK: 内部
    private let resolver: PlaybackResolver
    private let player = AVQueuePlayer()
    /// 必须强持有：AVAssetResourceLoader 的 delegate 是弱引用
    private var loaders: [AuthResourceLoader] = []
    private var timeObserver: Any?
    private var cancellables = Set<AnyCancellable>()
    private var loadGeneration = 0

    init(resolver: PlaybackResolver = AppServices.shared.resolver) {
        self.resolver = resolver
        setupObservers()
    }

    // MARK: - 队列操作
    func play(track: Track, in tracks: [Track]) {
        guard let idx = tracks.firstIndex(of: track) else { return }
        queue = tracks
        currentIndex = idx
        Task { await loadCurrent() }
    }

    func append(_ track: Track) {
        queue.append(track)
    }

    func remove(at offsets: IndexSet) {
        for offset in offsets.sorted(by: >) where queue.indices.contains(offset) {
            queue.remove(at: offset)
            if offset < currentIndex { currentIndex -= 1 }
        }
        currentIndex = max(0, min(currentIndex, queue.count - 1))
    }

    func move(from source: IndexSet, to destination: Int) {
        let indices = source.sorted().filter { queue.indices.contains($0) }
        guard !indices.isEmpty else { return }
        let picked = indices.map { queue[$0] }
        for idx in indices.reversed() { queue.remove(at: idx) }
        let shifted = destination - source.filter { $0 < destination }.count
        let target = min(max(0, shifted), queue.count)
        queue.insert(contentsOf: picked, at: target)
    }

    func jump(to index: Int) {
        guard queue.indices.contains(index) else { return }
        currentIndex = index
        Task { await loadCurrent() }
    }

    func next() {
        guard currentIndex + 1 < queue.count else {
            pause()
            return
        }
        currentIndex += 1
        Task { await loadCurrent() }
    }

    func previous() {
        // 3 秒内按「上一首」，否则回到开头（与主流播放器一致）
        if currentTime > 3 { seek(to: 0); return }
        guard currentIndex > 0 else { seek(to: 0); return }
        currentIndex -= 1
        Task { await loadCurrent() }
    }

    // MARK: - 播控
    func play() {
        guard player.currentItem != nil else {
            Task { await loadCurrent() }
            return
        }
        player.play()
        isPlaying = true
        updateNowPlaying()
    }

    func pause() {
        player.pause()
        isPlaying = false
        updateNowPlaying()
    }

    func toggle() { isPlaying ? pause() : play() }

    func seek(to time: TimeInterval) {
        let cm = CMTimeMakeWithSeconds(max(0, time), preferredTimescale: 600)
        player.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                self?.currentTime = time
                self?.updateNowPlaying()
            }
        }
    }

    func setQuality(_ newQuality: MusicQuality) {
        guard newQuality != quality else { return }
        quality = newQuality
        if let ref = current?.ref {
            resolver.invalidate(ref)
        }
        Task { await loadCurrent() }
    }

    /// 第三方源解析失败后的「行内重试」：清缓存重新解析
    func retryCurrent() {
        if let ref = current?.ref { resolver.invalidate(ref) }
        Task { await loadCurrent() }
    }

    // MARK: - 载入当前曲目
    private func loadCurrent() async {
        guard let track = current else { return }
        loadGeneration += 1
        let generation = loadGeneration
        resolution = .resolving

        do {
            let playback = try await resolver.resolve(track.ref, quality: quality)
            guard generation == loadGeneration else { return }
            apply(playback, for: track)
            resolution = .ready(playback)
            player.play()
            isPlaying = true
            updateNowPlaying()

            // 预取后续 1–2 首，避免切歌时等待解析
            let upcoming = Array(queue.dropFirst(currentIndex + 1).prefix(2).map { $0.ref })
            Task { await resolver.prefetch(upcoming) }

            // 封面异步加载完成后刷新锁屏信息
            Task { [weak self] in
                guard let data = await ArtworkCache.shared.data(for: track),
                      let image = UIImage(data: data) else { return }
                guard let self = self, let t = self.current else { return }
                NowPlayingCenter.update(track: t, isPlaying: self.isPlaying,
                                        currentTime: self.currentTime,
                                        duration: self.duration, artwork: image)
            }
        } catch {
            guard generation == loadGeneration else { return }
            resolution = .failed(error.localizedDescription)
            isPlaying = false
            // 自动跳过失效曲目，不让第三方源拖垮整条队列
            if currentIndex + 1 < queue.count {
                resolution = .fallback(source: track.sourceID, reason: "解析失败，已跳过")
                next()
            }
        }
    }

    private func apply(_ playback: ResolvedPlayback, for track: Track) {
        loaders.removeAll()
        let asset: AVURLAsset
        if playback.url.isFileURL || playback.headers.isEmpty {
            // 离线文件 / 无需鉴权的直链：直接交给 AVFoundation，避免自定义 scheme 的额外开销
            asset = AVURLAsset(url: playback.url)
        } else {
            let loader = AuthResourceLoader(url: playback.url, headers: playback.headers)
            loaders.append(loader)
            asset = loader.makeAsset()
        }
        let item = AVPlayerItem(asset: asset)
        player.removeAllItems()
        if player.canInsert(item, after: nil) { player.insert(item, after: nil) }
        duration = track.duration > 0 ? track.duration : 0
        currentTime = 0
    }

    private func updateNowPlaying() {
        guard let track = current else { return }
        NowPlayingCenter.update(track: track, isPlaying: isPlaying,
                                currentTime: currentTime, duration: duration)
    }

    // MARK: - 观察者（Combine 版，避免 @objc selector 的主线程隔离问题）
    private func setupObservers() {
        let interval = CMTimeMake(value: 1, timescale: 2)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            let seconds = CMTimeGetSeconds(time)
            Task { @MainActor in
                guard let self = self else { return }
                self.currentTime = seconds.isFinite ? max(0, seconds) : 0
                if self.duration <= 0, let itemDuration = self.player.currentItem?.duration,
                   CMTimeGetSeconds(itemDuration).isFinite {
                    self.duration = CMTimeGetSeconds(itemDuration)
                }
                self.updateNowPlaying()
            }
        }

        NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in Task { @MainActor in self?.next() } }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .ntRemotePlay)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in Task { @MainActor in self?.play() } }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: .ntRemotePause)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in Task { @MainActor in self?.pause() } }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: .ntRemoteToggle)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in Task { @MainActor in self?.toggle() } }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: .ntRemoteNext)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in Task { @MainActor in self?.next() } }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: .ntRemotePrevious)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in Task { @MainActor in self?.previous() } }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: .ntRemoteSeek)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                guard let position = note.userInfo?["position"] as? TimeInterval else { return }
                Task { @MainActor in self?.seek(to: position) }
            }
            .store(in: &cancellables)
    }
}
