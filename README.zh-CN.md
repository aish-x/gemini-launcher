# Gemini 多开助手 (Gemini Multi-Instance)

[English](README.md) | **简体中文** | [下载最新 Release](../../releases/latest)

面向 macOS 13 及以上版本的轻量级多实例管理与辅助功能自动审批助手，用于管理本机安装的 `Gemini.app` 与多开分身（`Gemini-<N>.app`），自动检测分身与原版版本差异并一键同步升级、创建/删除分身、按实例开关自动允许策略，并在本地维护可一键清空的审批审计日志。界面默认跟随 macOS 系统语言（自动切换英文 / 简体中文），也可在应用菜单 **语言 / Language** 中随时手动切换。

> **非官方声明**：本项目为独立开源工具，与 Google LLC 或 Apple Inc. 无隶属、背书或赞助关系。代码中引用的 `com.google.GeminiMacOS` 仅用于识别本机已安装的目标应用 Bundle ID。

## 主要功能

- **自动发现与版本对比**：扫描 `/Applications` 与 `~/Applications` 下符合规范的 `Gemini.app` 与 `Gemini-<N>.app`（校验 `CFBundleIdentifier` 与可执行文件），展示每个实例的版本号、与原版 `Gemini.app` 的同步状态，以及是否存在需重启生效的旧进程。
- **分身一键同步升级**：原版 `Gemini.app` 由用户自行手动更新；多开助手自动检测版本落后的分身，支持单个分身升级、重新同步或「升级分身 (N)」批量同步至原版版本。升级过程采用临时目录原子替换与本地自签名校验，运行中的分身会在确认后优雅退出并在升级完成后自动重新打开，独立登录态与聊天数据完整保留。
- **分身创建与安全删除**：支持在应用内直接基于原版 `Gemini.app` 创建新的独立分身（自动分配编号 `Gemini-<N>.app` 与独立 Bundle ID `com.google.GeminiMacOS.clone<N>`）；支持删除分身（原版受硬编码保护，禁止修改或删除），删除前弹出高危确认框（默认回车为「取消」防止误删），默认仅将 `.app` 移至废纸篓，可选勾选彻底清理对应分身的本地数据。
- **增强型自动审批引擎**：
  - 同时扫描对话历史列表与新版 Gemini 的底部固定确认卡（`OmnichatView` bottom-pinned card）、多面板/单面板窗口及 `remy_confirmation_card` 等结构。
  - 支持大小写与弯引号归一化、快捷键后缀剥离（如 `(⌘↩)` / `，键盘快捷键为...`）、多层祖先卡片容器识别及非破坏性上下文确认卡。
  - 支持流式输出期间的可操作确认卡重试、后台实例免全局空闲阻塞、滚动可见（`AXScrollToVisible`）与多动作回退点击（`AXPress` / `AXConfirm` / 聚焦重试），并内置高危操作黑名单（拒绝点击删除、退出、登录、系统设置与支付/购买确认）。
- **本地审批审计日志与一键清空**：
  - 按实例以 JSON Lines 格式写入 `~/Library/Application Support/Gemini Instance Launcher/Instances/`（目录权限 `0700`、文件权限 `0600`、追加写入带 `O_NOFOLLOW | O_CLOEXEC` 防符号链接保护），支持单文件 `2 MiB` 轮转、后台异步加载与增量追加（避免日志过大卡顿）。
  - 审批记录窗口提供「清空记录」按钮，二次确认后一键清空全部本地日志。
- **中英双语原生界面与矢量图标**：随 macOS 系统语言自动显示英文或简体中文（支持菜单内手动切换），并在构建阶段通过 `DrawLauncherIcon.swift` 与 `iconutil` 生成多分辨率 `LauncherIcon.icns`。

## 图文使用教程

> 以下界面示意图均使用脱敏示例数据渲染，对应 **v1.14** 简体中文界面。

### 1. 安装并授予辅助功能权限

1. 前往 [GitHub Releases](../../releases/latest) 下载 Universal（同时支持 Apple Silicon 与 Intel）`.dmg` 或 `.zip` 安装包，或在仓库根目录运行 `bash install.sh` 自动编译、运行内置自检并安装到 `/Applications/Gemini Multi-Instance.app`（简体中文 macOS 下访达会自动显示为 **Gemini 多开助手**）。
   - 从 Releases 下载的临时自签名版本如首次打开被 macOS 门禁（Gatekeeper）拦截，可在终端运行：`xattr -cr "/Applications/Gemini Multi-Instance.app"`。
2. 打开「Gemini 多开助手」。如果顶部状态栏提示「等待辅助功能授权」，点击右下角 **授权辅助功能**，按弹窗指引前往「系统设置 → 隐私与安全性 → 辅助功能」勾选 **Gemini 多开助手**。
   - 若本地重新编译或更名后列表中已勾选但仍提示未授权，点击弹窗中的 **重置旧授权记录** 后重新勾选即可。

### 2. 主窗口：创建分身、同步升级与开关自动允许

![Gemini 多开助手主窗口](docs/images/launcher-home.png)

- **新建分身**：点击右上角 **+ 新建分身**（快捷键 `⌘N`），输入编号（`2`–`99`）即可基于原版 `Gemini.app` 生成独立分身（`Gemini-<N>.app`），拥有独立的登录态与聊天记录。
- **同步升级分身**：原版 `Gemini.app` 手动更新后，版本落后的分身会以橙色提示（如 `v1.156 → 可升级至 v1.158`）。点击单行 **升级** 或顶部 **升级分身 (N)**（快捷键 `⌘U`）即可一键同步至原版版本，登录态与对话数据完整保留。
- **删除分身**：点击分身行的红色垃圾桶图标删除分身（原版受保护不可删除）；默认仅将 `.app` 移至废纸篓，需要彻底清理时可在确认弹窗中勾选删除本地数据。
- **按实例开启自动允许**：打开对应实例右侧的 **自动允许** 开关即可自动点击非高危确认卡；临时停用可勾选左下角 **暂停自动允许**，常用时可勾选 **登录时打开**。

### 3. 审批记录：按条件筛选与一键清空

![审批记录窗口](docs/images/approval-audit.png)

- 点击主窗口右上角 **审批记录**（快捷键 `⌘L`）打开审计日志窗口，支持按关键词、实例、结果（已点击允许 / 观察到继续回答 / 点击失败）与时间范围组合筛选。
- 点击 **打开日志文件夹** 可在 Finder 中定位本地脱敏 `.jsonl` 日志目录；点击 **清空记录** 并二次确认后可一键清除全部受管审批日志。

## 环境要求

- macOS 13.0 或更高版本（支持 Apple Silicon 与 Intel）
- 从源码构建时需安装 Xcode Command Line Tools（提供 `/usr/bin/swift`、`/usr/bin/swiftc`、`/usr/bin/iconutil`、`/usr/bin/plutil`、`/usr/bin/codesign`）

## 构建、安装与打包

本仓库已内置完整的 `AutoAllowEngine.swift` 与 `CloneManager.swift`，开箱即可直接构建安装：

```bash
# 编译、运行内置中英双语自检并安装到 /Applications/Gemini Multi-Instance.app
bash install.sh

# 打包 Universal (arm64 + x86_64) .dmg、.zip 与 SHA256SUMS.txt 到 ./dist
bash scripts/build-package.sh dist

# 如本机钥匙串有持久化代码签名证书，可显式指定以在升级后保留辅助功能授权
CODESIGN_IDENTITY="Your Signing Identity" bash install.sh

# 如需指定外部引擎源码覆盖，也可传入 ENGINE_SWIFT
ENGINE_SWIFT=/path/to/AutoAllowEngine.swift bash install.sh
```

脚本会在临时目录完成编译、`--self-test` 自检与签名校验，校验通过后再原子替换 `/Applications/Gemini Multi-Instance.app`（如存在旧名称 `/Applications/Gemini 多开助手.app` 或 `/Applications/Gemini 启动器.app` 会自动迁移清理，同时保留已有开关配置与审批日志）。运行更新前请先退出正在运行的 `Gemini 多开助手`。

## 命令行参数与自检

安装完成后可直接调用应用包内可执行文件：

```bash
# 运行全部内置单元测试（审批引擎、分身管理、审计日志）
"/Applications/Gemini Multi-Instance.app/Contents/MacOS/GeminiInstanceLauncher" --self-test

# 列出已发现实例、版本、同步状态与自动允许开关
"/Applications/Gemini Multi-Instance.app/Contents/MacOS/GeminiInstanceLauncher" --list

# 输出脱敏辅助功能诊断信息（不包含对话标题或提示词内容）
"/Applications/Gemini Multi-Instance.app/Contents/MacOS/GeminiInstanceLauncher" --diagnose
```

## 权限与隐私说明

- **辅助功能权限**：自动点击操作依赖 macOS「系统设置 → 隐私与安全性 → 辅助功能」授权。本地临时自签名（`codesign --sign -`）每次重编都会生成新的 CDHash，仅在系统设置中反复切换旧开关无法刷新 CDHash；因此 `install.sh` 会在临时自签名安装后自动执行 `tccutil reset Accessibility` 清理陈旧授权记录，应用内「授权辅助功能」也内置了「重置旧授权记录」按钮。如希望升级后无需重新勾选，可通过 `CODESIGN_IDENTITY` 使用固定本地代码签名证书。
- **最小化日志与脱敏**：审批日志仅保存在本机用户目录下，操作字段仅记录脱敏分类（如「运行命令」「访问文件或文件夹」「工具 · <名称>」），绝不记录原始命令行参数、文件路径或敏感凭据；对话标题截断为最多 180 个字符，且支持一键清空。提交 Issue、截图或 PR 前请先脱敏，切勿上传 `.jsonl` 日志文件。
- **原版与系统安全边界**：分身创建、升级与删除均通过原生 `PropertyListSerialization`、`FileManager` 与 `Process` 参数数组执行（无 shell 拼接），拒绝处理符号链接，并硬编码禁止修改或删除原版 `Gemini.app`。
- **打包提示**：在 macOS 下制作源码归档时建议设置 `COPYFILE_DISABLE=1`，避免附带本地扩展属性。

## 相关文档

- [变更日志](CHANGELOG.zh-CN.md)（[English](CHANGELOG.md)）
- [贡献指南](CONTRIBUTING.zh-CN.md)（[English](CONTRIBUTING.md)）
- [安全策略](SECURITY.zh-CN.md)（[English](SECURITY.md)）
- [行为准则](CODE_OF_CONDUCT.zh-CN.md)（[English](CODE_OF_CONDUCT.md)）
- [发布清单](RELEASE_CHECKLIST.zh-CN.md)（[English](RELEASE_CHECKLIST.md)）

## 许可证

本项目采用 [MIT License](LICENSE) 许可。
