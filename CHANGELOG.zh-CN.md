# 变更日志

[English](CHANGELOG.md) | **简体中文**

格式参考 [Keep a Changelog](https://keepachangelog.com/zh-CN/1.1.0/)。

## [1.14]

### Added

- **中英双语原生界面**：默认跟随 macOS 系统语言自动切换英文与简体中文，并在应用菜单栏新增 **语言 / Language** 切换菜单（跟随系统 / English / 简体中文）；同时内嵌 `en.lproj` 与 `zh-Hans.lproj` 本地化名称。
- **GitHub Actions 通用安装包自动编译发布**：新增 `scripts/build-package.sh` 与 `.github/workflows/release.yml`，推送 `v*` 标签即可在 GitHub Actions（`macos-15`）上自动编译并发布 Universal（`arm64` + `x86_64`）`.dmg`、`.zip` 与 `SHA256SUMS.txt`。

### Changed

- 应用正式更名为 **Gemini Multi-Instance**（简体中文 macOS 访达自动本地化显示为 **Gemini 多开助手**），安装路径统一为 `/Applications/Gemini Multi-Instance.app`；`install.sh` 自动迁移清理旧版 `/Applications/Gemini 多开助手.app` 与 `/Applications/Gemini 启动器.app`，同时保留既有 Bundle ID、开关配置与本地审批日志目录兼容。
- `install.sh` 支持通过 `CODESIGN_IDENTITY` 指定持久化签名证书；在使用临时自签名（`-`）安装时自动执行 `tccutil reset Accessibility` 清除旧 CDHash 授权缓存。

### Fixed

- 修复本地重新编译/更名后，在系统设置中切换既有辅助功能开关仍提示「等待辅助功能授权」的问题：新增实时监听 `com.apple.accessibility.api` 状态变更、菜单内「重新启动 Gemini 多开助手」，以及「授权辅助功能」弹窗内一键「重置旧授权记录」。

## [1.13]

### Added

- **分身版本检测与一键升级**（`CloneManager.swift`、`Launcher.swift`）：读取原版 `Gemini.app` 与各分身版本号，自动标识落后于原版的分身及已替换但需重启生效的运行实例，支持单分身升级、重新同步以及「升级分身 (N)」批量同步至原版版本；升级采用临时目录原子替换、本地自签名校验，并在用户确认后优雅退出及重启运行中的分身。
- **分身创建与防误删管理**：支持在启动器内新建独立分身（`Gemini-<N>.app`）与删除分身；删除前提供高危二次确认弹窗（默认焦点为「取消」防止回车误删），默认将应用包移至废纸篓，可选勾选同时清理该分身隔离数据；原版 `Gemini.app` 受硬编码保护禁止修改或删除。
- **审批记录一键清空与性能优化**（`ApprovalAudit.swift`）：新增「清空记录」按钮及确认弹窗，一键删除全部受管实例日志文件及历史迁移文件；审批记录窗口改为后台异步读取与实时事件增量追加，避免记录增多时主线程卡顿。
- **开源内置审批引擎**（`AutoAllowEngine.swift`）与 `--diagnose` 脱敏诊断模式：仓库自包含完整源码，`install.sh` 与 CI 直接编译并执行全套单元测试。

### Fixed

- 修复升级新版 Gemini（1.156+）后自动点击确认在多种场景下检测不到或点击不生效的问题：
  - 新增对聊天面板底部固定确认卡（`OmnichatView` bottom-pinned card）、多面板/单面板窗口及 `remy_confirmation_card` 结构的扫描。
  - 向上回溯祖先容器定位完整卡片与提示文本，修复操作分类退化与指纹碰撞问题。
  - 修复按钮文案大小写、弯引号、`Don’t Allow`、`在此对话中允许`、`(⌘↩)` 快捷键后缀及嵌套文本标签识别。
  - 放宽后台实例空闲等待（仅阻塞活跃前台实例，避免用户在其他应用打字时后台实例卡死），提高 AX 通信超时至 2 秒，支持流式回答中的确认卡重试，并引入 `AXScrollToVisible`、`AXConfirm`/命名动作回退与重试聚焦点击。

## [1.12]

### Added

- 首个开源发布基线（对应 `Info.plist` 中 `CFBundleShortVersionString = 1.12`、`CFBundleVersion = 13`）。
- 完整开源治理、格式规范与自动化文件：`LICENSE`（MIT）、文件级 `SPDX-License-Identifier`、`.editorconfig`、`.gitignore`、`README.md`、`CONTRIBUTING.md`、`CODE_OF_CONDUCT.md`、`SECURITY.md`、`RELEASE_CHECKLIST.md`、`.github/ISSUE_TEMPLATE/`、`.github/PULL_REQUEST_TEMPLATE.md` 与 `.github/workflows/ci.yml`。
- `install.sh` 统一入口文件命名为 `AutoAllowEngine.swift`（支持 `ENGINE_SWIFT` 环境变量与 `main.swift`，并自动兼容上级目录既有的 `*-auto-allow.swift`）。

### Changed

- 脱敏 `ApprovalAudit.swift` 单元测试中的会话名称、工具操作示例与固定时区配置，保持所有断言与运行行为不变。
