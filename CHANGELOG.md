# Changelog

**English** | [简体中文](CHANGELOG.zh-CN.md)

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [1.14]

### Added

- **Bilingual English / Simplified Chinese Native UI**: Automatically follows the macOS system language (`en` / `zh-Hans`), includes a **Language / 语言** switcher in the app menu bar (`System Default` / `English` / `简体中文`), and ships localized `InfoPlist.strings` so Finder displays the localized app name.
- **Automated Universal Release Packaging**: Added `scripts/build-package.sh` and `.github/workflows/release.yml` to build Universal (`arm64` + `x86_64`) `.dmg`, `.zip`, and `SHA256SUMS.txt` installers automatically on GitHub Actions (`macos-15`) for every `v*` tag.

### Changed

- Officially renamed the app to **Gemini Multi-Instance** (with localized Simplified Chinese display name), installed at `/Applications/Gemini Multi-Instance.app`; `install.sh` automatically migrates and removes legacy installs while preserving the Bundle ID, toggle settings, and local audit log directory.
- Added `CODESIGN_IDENTITY` support in `install.sh` for persistent code-signing certificates; automatically runs `tccutil reset Accessibility` on ad-hoc (`-`) installs to clear stale CDHash authorization entries.

### Fixed

- Fixed an issue where macOS still reported "Waiting for Accessibility authorization" even when the toggle appeared enabled in System Settings after local rebuilds or renames: added live `com.apple.accessibility.api` change observation, a menu item to relaunch the app, and a one-click **Reset Stale Authorization** button in the Accessibility prompt.

## [1.13]

### Added

- **Clone Version Detection & One-Click Upgrade** (`CloneManager.swift`, `Launcher.swift`): Reads versions for the original `Gemini.app` and all clones, flags outdated clones and running processes needing restart, and supports single-clone upgrade, re-sync, and batch **"Upgrade Clones (N)"** via atomic temporary replacement, local signing verification, and graceful quit/relaunch.
- **Clone Creation & Safe Deletion**: Supports creating isolated clones (`Gemini-<N>.app`) and deleting clones inside the app; deletion shows a high-risk confirmation dialog (defaulting Return to **Cancel**), moves only the `.app` bundle to Trash by default, and optionally removes isolated clone data. Original `Gemini.app` is hard-coded as protected.
- **One-Click Clear & Audit Performance** (`ApprovalAudit.swift`): Added a **Clear Logs** button with confirmation to delete all managed instance and legacy log files; moved audit log loading to a background queue with incremental live appends.
- **Self-Contained Approval Engine** (`AutoAllowEngine.swift`) and redacted `--diagnose` mode: repository builds and passes full self-tests out of the box in `install.sh` and CI.

### Fixed

- Fixed auto-approval detection and click reliability on newer Gemini desktop versions (1.156+):
  - Added scanning for bottom-pinned confirmation cards (`OmnichatView`), multi-pane/single-pane windows, and `remy_confirmation_card` layouts.
  - Added ancestor container traversal to capture full card titles/prompts and prevent action categorization fallbacks or fingerprint collisions.
  - Improved normalization for button case, smart quotes, `Don't Allow`, localized allow-for-this-chat labels, `(⌘↩)` shortcut suffixes, and nested text labels.
  - Relaxed idle gating for background instances (only gating the active frontmost app), raised AX messaging timeout to 2 seconds, added retries for actionable cards during streaming, and added `AXScrollToVisible`, `AXConfirm`/named-action fallbacks, and focus-retry clicking.

## [1.12]

### Added

- Initial open-source baseline (`CFBundleShortVersionString = 1.12`, `CFBundleVersion = 13`).
- Complete open-source governance, formatting, and CI files: `LICENSE` (MIT), file-level `SPDX-License-Identifier` headers, `.editorconfig`, `.gitignore`, `README.md`, `CONTRIBUTING.md`, `CODE_OF_CONDUCT.md`, `SECURITY.md`, `RELEASE_CHECKLIST.md`, `.github/ISSUE_TEMPLATE/`, `.github/PULL_REQUEST_TEMPLATE.md`, and `.github/workflows/ci.yml`.
- Standardized engine entry filename in `install.sh` to `AutoAllowEngine.swift` (with `ENGINE_SWIFT`, `main.swift`, and parent-directory `*-auto-allow.swift` fallback support).

### Changed

- Redacted session titles, tool names, and fixed timezones in `ApprovalAudit.swift` unit tests while preserving all assertions and runtime behavior.
