# 版本号规则（VERSION RULES）

- 修复 Bug → `MARKETING_VERSION` +0.0.1（例：2.0.0 → 2.0.1）。
- 新增功能 → +0.1 并清空补丁位（例：2.0.1 上新增功能 → 2.1.0）。
- 每次构建同步递增 `CURRENT_PROJECT_VERSION`（内部构建号 build number）。
- 当前版本：**2.0.0（build 1）**。
- 版本号在 `project.yml` 的 `targets.MTune.settings.base` 中手动维护；CI 不自动改版本号，只按约定读取。
- `2.0` 分支作为当前开发主线，版本号从 **2.0.0** 起算；`main` 分支保留原 v3.3.12 稳定版不动，
  由用户决定何时合并。

## 构建与产物

- 未签名 IPA 由 GitHub Actions `macos-26` runner 产出，产物名固定为 `MTune-unsigned.ipa`。
- v3.3.8 起构建产物**直发 GitHub Releases**；v2.0 起改为**单轨不可变发布**：
  每次构建发布一个独立的版本存档 tag `v<版本>-build<build>`（asset `MTune-unsigned-v<版本>-build<build>.ipa`），
  tag 已存在则跳过、**绝不覆盖历史**，所有历史版本永久保留；
  不再维护固定 tag `mtune-unsigned-latest`（取消 `--clobber` 覆盖入口）。
- Release 正文自动从 `CHANGELOG.md` 提取对应版本的更新内容（`## <版本>` 到下一个 `##` 之间），
  写明本版「新增功能」与「修复内容」；CHANGELOG 缺失或无对应条目时退回通用说明。
- 不再上传 IPA artifact、也不额外打 zip；`xcodebuild.log` 仍作为 artifact 保留
  （工作流 `permissions: contents: write`）。
- Bundle ID：`cn.mtune.ios.sideload`；最低部署目标：`16.0`。
- 工程名 / target / scheme / `.app` 目录 / 可执行文件统一为 `MTune`，改动命名时需同步更新工作流里的产物路径校验。
- 更新日志维护在 `CHANGELOG.md`，发布时正文写明「新增功能」与「修复内容」。
- v3.3.10 起 App 内「更新日志 / 更新说明」（`Beans/Changelog.swift`）只保留功能更新与问题修复；
  构建、发布、接口实现与改动范围说明等仅记在仓库 `CHANGELOG.md`，不进入 App 界面。
- v3.3.9 起下载任务清单持久化在 App 内 `Documents/MTuneDownloads/tasks.json`（与 `index.json` 并列），
  不由 CI 生成、不进 Release；音频与侧车封面同样只存在用户设备上。
- v3.3.11 起已下载歌曲的歌词侧车 `<同名>.mtunelyric.json` 同样只存在用户设备的下载目录，
  随歌曲一起创建 / 删除，不进仓库、不进 Release。
- v3.3.12 起第三方音源的来源链接与导入时的原始名称保存在 App 本机配置中，更新只在本机重新拉取合并，
  不经过自建后端、不进仓库、不进 Release。
