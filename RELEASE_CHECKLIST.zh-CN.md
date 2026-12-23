# 开源发布清单 (Release Checklist)

[English](RELEASE_CHECKLIST.md) | **简体中文**

本目录已按开源要求完成代码规范、完整内置引擎、双语文档模板与隐私脱敏整理。

## 本地提交与发布步骤

1. 复核工作区全部文件与差异，确认未混入个人邮箱、姓名、本机用户名、主机名、`.DS_Store` 或真实业务日志。
2. 在确认无误后初始化或提交至目标 Git 仓库（建议在仓库设置中启用 noreply 提交邮箱）。
3. 在代码托管平台开启 **Private vulnerability reporting**（配合 `SECURITY.md`）。
4. 确认 macOS CI（`.github/workflows/ci.yml`）的脚本与 plist 校验、SPDX 头检查、图标打包、Universal（`arm64` + `x86_64`）完整构建、中英双语 `--self-test` 单元测试及隐私扫描全部通过。
5. 推送版本标签（例如 `git tag v1.14 && git push origin v1.14`）或手动触发 `.github/workflows/release.yml`，由 GitHub Actions 自动编译并上传 Universal `.dmg`、`.zip` 与 `SHA256SUMS.txt` 到 GitHub Releases。
6. 如需手动制作源码或预编译压缩包，打包时设置 `COPYFILE_DISABLE=1` 避免携带 macOS 扩展属性，并附带 `shasum -a 256` 校验值。
