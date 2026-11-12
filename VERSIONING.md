# 版本号规则（VERSION RULES）

- 修复 Bug → `MARKETING_VERSION` +0.0.1（例：3.0.0 → 3.0.1）。
- 新增功能 → +0.1 并清空补丁位（例：3.0.1 上新增功能 → 3.1）。
- 每次构建同步递增 `CURRENT_PROJECT_VERSION`（内部构建号 build number）。
- 当前版本：**3.3.6（build 11）**。
- 版本号在 `project.yml` 的 `targets.MTune.settings.base` 中手动维护；CI 不自动改版本号，只按约定读取。

## 构建与产物

- 未签名 IPA 由 GitHub Actions `macos-26` runner 产出，产物名固定为 `MTune-unsigned.ipa`。
- v3.3 起构建产物**直发 GitHub Releases**（固定 tag `mtune-unsigned-latest`，每次 `--clobber` 覆盖最新），
  不再上传 IPA artifact、也不额外打 zip；`xcodebuild.log` 仍作为 artifact 保留（工作流 `permissions: contents: write`）。
- Bundle ID：`cn.mtune.ios.sideload`；最低部署目标：`16.0`。
- 工程名 / target / scheme / `.app` 目录 / 可执行文件统一为 `MTune`，改动命名时需同步更新工作流里的产物路径校验。
- 更新日志维护在 `CHANGELOG.md`，发布时正文写明「新增功能」与「修复内容」。
