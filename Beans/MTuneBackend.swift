import Foundation

/// MTune 自建后端统一配置。
///
/// 域名已配置 SSL，App、管理后台与汽水音乐解析共用同一个域名：
///   - `/beans/*`  : 设备注册、心跳、问题反馈、公告、下载授权、专属 ID、开发者接口
///   - `/qishui/*` : 汽水音乐解析代理（歌单 / 搜索 / 播放直链 / 歌词 / 评论）
///
/// 设计原则（fail-open）：后端「请求阀门」常开，域名写死在 App 中，服务端部署完成后
/// 重启 App 即自动连上，无需重新构建。若后端尚未部署 / 不可达 / 返回错误或非法数据：
///   1. 自动流程（启动上报、心跳、反馈历史）静默失败，不弹提示、不阻塞任何界面；
///   2. 只有后端明确返回 `ok == true` 且为合法 JSON 的响应才会写入本地状态，
///      因此绝不会因为一个错误响应把「下载权限」锁死或把设备误判为拉黑；
///   3. 播放、搜索、下载、本地音乐、NAS 等功能完全不依赖后端，照常可用。
/// 用户主动触发的操作（提交反馈、开发者工具、检查更新）在后端离线时可以给出
/// 「后端暂不在线」类中性提示，属于预期行为。
enum MTuneBackend {
    /// 已配置 SSL 的自建后端根地址
    static let origin = "https://mtune.naeeo.com"
    /// 主服务（设备 / 反馈 / 云控 / 开发者接口）根路径
    static let beansRoot = origin + "/beans"
    /// 汽水音乐解析代理根路径
    static let qishuiRoot = origin + "/qishui"
    /// 健康检查地址
    static let healthURL = beansRoot + "/health"
}
