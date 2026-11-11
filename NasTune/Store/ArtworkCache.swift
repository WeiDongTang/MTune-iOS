import Foundation
import UIKit

// MARK: - 封面缓存（内存 + 磁盘，异步加载）
/// 锁屏 / 控制中心 / CarPlay 的 MPNowPlayingInfoCenter 需要 UIImage，
/// 这里做一层轻量缓存，避免每次进度回调都发起网络请求。
final class ArtworkCache {

    static let shared = ArtworkCache()

    private var memory: [String: Data] = [:]
    private let lock = NSLock()
    private lazy var diskDir: URL = {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Artwork", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private init() {}

    private func key(for track: Track) -> String {
        let raw = track.artworkURL?.absoluteString ?? track.id
        return raw.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? track.id
    }

    func cachedData(for track: Track) -> Data? {
        let k = key(for: track)
        lock.lock(); let hit = memory[k]; lock.unlock()
        if let hit = hit { return hit }
        let file = diskDir.appendingPathComponent(k)
        if let data = try? Data(contentsOf: file) {
            lock.lock(); memory[k] = data; lock.unlock()
            return data
        }
        return nil
    }

    func data(for track: Track) async -> Data? {
        if let cached = cachedData(for: track) { return cached }
        guard let url = track.artworkURL else { return nil }
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            guard !data.isEmpty else { return nil }
            store(data, for: track)
            return data
        } catch {
            return nil
        }
    }

    private func store(_ data: Data, for track: Track) {
        let k = key(for: track)
        lock.lock(); memory[k] = data; lock.unlock()
        try? data.write(to: diskDir.appendingPathComponent(k), options: .atomic)
    }
}
