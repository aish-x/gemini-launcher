# Gemini Multi-Instance

**English** | [简体中文](README.zh-CN.md) | [Download Latest Release](../../releases/latest)

A lightweight macOS 13+ utility for managing multiple local instances of `Gemini.app` and clones (`Gemini-<N>.app`). It automatically compares clone versions against the original app for one-click synchronized upgrades, creates and safely removes clones, toggles Accessibility-based auto-approval per instance, and maintains a local, one-click-clearable approval audit log. The app UI automatically follows your macOS system language (English or Simplified Chinese) and can be switched anytime from the app menu (**Language**).

> **Unofficial Notice**: This is an independent open-source tool and is not affiliated with, endorsed by, or sponsored by Google LLC or Apple Inc. References to `com.google.GeminiMacOS` are used solely to identify locally installed target application bundles.

## Key Features

- **Automatic Discovery & Version Comparison**: Scans `/Applications` and `~/Applications` for valid `Gemini.app` and `Gemini-<N>.app` bundles (verifying `CFBundleIdentifier` and executable integrity), displaying each instance's version, sync status relative to the original `Gemini.app`, and whether a running process needs a restart after an upgrade.
- **One-Click Clone Sync & Upgrade**: Keep the original `Gemini.app` updated manually; Gemini Multi-Instance automatically detects outdated clones and supports single-clone upgrade, re-sync, or batch **Upgrade Clones (N)**. Upgrades use atomic temporary-directory replacement and local ad-hoc code-signing verification; running clones quit gracefully after confirmation and relaunch automatically with login sessions and chat history intact.
- **Clone Creation & Safe Deletion**: Create new isolated clones directly from the original `Gemini.app` (automatically assigning `Gemini-<N>.app` and an isolated Bundle ID `com.google.GeminiMacOS.clone<N>`). The original `Gemini.app` is hard-coded as read-only and cannot be modified or deleted. Clone deletion requires an explicit high-risk confirmation dialog (defaulting Return to **Cancel**), moves only the `.app` bundle to Trash by default, and optionally cleans up isolated local data.
- **Enhanced Auto-Approval Engine**:
  - Scans both conversation history rows and newer bottom-pinned confirmation cards (`OmnichatView`), multi-pane/single-pane windows, and `remy_confirmation_card` layouts.
  - Matches both English and Simplified Chinese Gemini confirmation prompts, normalizes case and smart quotes, strips keyboard shortcut suffixes (such as `(⌘↩)`), resolves ancestor card containers, and supports non-destructive contextual confirmation cards.
  - Retries actionable cards during streaming responses, avoids blocking background instances on global input idle, scrolls buttons into view (`AXScrollToVisible`) with multi-action click fallbacks (`AXPress` / `AXConfirm` / focus retry), and enforces a built-in high-risk blocklist (never clicks delete, quit, sign-in, System Settings, or payment/purchase confirmations).
- **Local Approval Audit Log & One-Click Clear**:
  - Writes per-instance JSON Lines logs under `~/Library/Application Support/Gemini Instance Launcher/Instances/` (`0700` directory, `0600` files, opened with `O_NOFOLLOW | O_CLOEXEC` against symlink attacks), with `2 MiB` log rotation, asynchronous background loading, and incremental live appends.
  - Includes a **Clear Logs** button in the audit window to wipe all managed local logs after confirmation.
- **Bilingual Native UI & Vector App Icon**: Automatically displays English or Simplified Chinese based on macOS system language (with manual override in the app menu) and generates multi-resolution `LauncherIcon.icns` at build time using `DrawLauncherIcon.swift` and `iconutil`.

## Quick Start & Visual Guide

> The UI previews below are rendered with anonymized sample data, corresponding to the **v1.14** English interface.

### 1. Install and Grant Accessibility Permission

1. Download the Universal (Apple Silicon & Intel) `.dmg` or `.zip` from [GitHub Releases](../../releases/latest), or run `bash install.sh` from the repository root to compile, run built-in self-tests, and install `/Applications/Gemini Multi-Instance.app`.
   - For ad-hoc signed builds downloaded from Releases, if macOS Gatekeeper blocks first launch, run: `xattr -cr "/Applications/Gemini Multi-Instance.app"`.
2. Launch **Gemini Multi-Instance**. If the status line shows waiting for Accessibility authorization, click **Grant Accessibility** in the bottom-right corner and enable **Gemini Multi-Instance** under **System Settings → Privacy & Security → Accessibility**.
   - If macOS still shows the app as untrusted after a local rebuild or rename (because ad-hoc signing changes the CDHash), click **Reset Stale Authorization** in the dialog and re-enable the toggle.

### 2. Main Window: Create Clones, Sync Upgrades & Toggle Auto-Allow

![Gemini Multi-Instance Main Window](docs/images/launcher-home-en.png)

- **New Clone**: Click **+ New Clone** (`⌘N`) and choose a clone number (`2`–`99`) to create an isolated `Gemini-<N>.app` with its own login state and chat history.
- **Sync & Upgrade Clones**: After updating the original `Gemini.app`, outdated clones are highlighted in orange (for example `v1.156 → Update to v1.158`). Click **Upgrade** on a row or **Upgrade Clones (N)** (`⌘U`) at the top to sync them without losing local data.
- **Delete Clone**: Click the red trash icon on a clone row (the original app is protected). By default only the `.app` bundle is moved to Trash; check the option in the confirmation dialog to also remove isolated data.
- **Per-Instance Auto-Allow**: Toggle **Auto-Allow** next to any instance to auto-approve non-destructive confirmation cards. Use **Pause Auto-Allow** to pause globally, or **Open at Login** to launch at login.

### 3. Approval Audit Log: Filter & One-Click Clear

![Approval Audit Window](docs/images/approval-audit-en.png)

- Click **Approval Audit** (`⌘L`) in the main window to inspect all recorded actions, with combined filters for keywords, instance, outcome (**Clicked Allow** / **Response Observed** / **Click Failed**), and time range.
- Click **Open Log Folder** to reveal the local `.jsonl` log folder in Finder, or **Clear Logs** to clear all managed audit logs after confirmation.

## Requirements

- macOS 13.0 or later (Apple Silicon or Intel)
- Xcode Command Line Tools (`/usr/bin/swift`, `/usr/bin/swiftc`, `/usr/bin/iconutil`, `/usr/bin/plutil`, `/usr/bin/codesign`) for building from source

## Build, Install & Package

The repository includes the full `AutoAllowEngine.swift` and `CloneManager.swift` sources out of the box:

```bash
# Compile, run built-in self-tests (EN & ZH), and install to /Applications/Gemini Multi-Instance.app
bash install.sh

# Build Universal (arm64 + x86_64) .dmg, .zip, and SHA256SUMS.txt into ./dist
bash scripts/build-package.sh dist

# Optionally specify a persistent local signing certificate to preserve Accessibility approval across rebuilds
CODESIGN_IDENTITY="Your Signing Identity" bash install.sh

# Optionally override the engine source file
ENGINE_SWIFT=/path/to/AutoAllowEngine.swift bash install.sh
```

The installer builds, runs `--self-test`, and verifies code signing in a temporary directory before atomically replacing `/Applications/Gemini Multi-Instance.app` (automatically migrating legacy installs while preserving settings and audit logs). Quit the running app before installing an update.

## CLI Flags & Self-Tests

```bash
# Run all built-in unit tests (approval engine, clone manager, audit log)
"/Applications/Gemini Multi-Instance.app/Contents/MacOS/GeminiInstanceLauncher" --self-test

# List discovered instances, versions, sync status, and auto-allow toggles
"/Applications/Gemini Multi-Instance.app/Contents/MacOS/GeminiInstanceLauncher" --list

# Print redacted Accessibility diagnostics (excludes conversation titles and prompt text)
"/Applications/Gemini Multi-Instance.app/Contents/MacOS/GeminiInstanceLauncher" --diagnose
```

## Permissions & Privacy

- **Accessibility Permission**: Automated clicking relies on macOS **System Settings → Privacy & Security → Accessibility**. Because local ad-hoc signing (`codesign --sign -`) generates a new CDHash on each build, `install.sh` automatically runs `tccutil reset Accessibility` on ad-hoc installs, and the app includes a **Reset Stale Authorization** button. Use `CODESIGN_IDENTITY` with a persistent local certificate to retain authorization across rebuilds.
- **Minimal, Redacted Local Logs**: Audit logs are stored exclusively under the local user directory. Action fields store redacted categories (such as "Run Command", "Access Files or Folders", or "Tool · `<Name>`") and never record raw shell arguments, file paths, or credentials. Conversation titles are truncated to 180 characters and can be cleared in one click. Always redact issues, screenshots, and PRs, and never upload `.jsonl` log files.
- **Safety Boundaries**: Clone creation, upgrade, and deletion use native `PropertyListSerialization`, `FileManager`, and `Process` argument arrays (no shell string interpolation), reject symlinks, and hard-code protection against modifying or deleting the original `Gemini.app`.
- **Packaging Note**: When creating source archives on macOS, set `COPYFILE_DISABLE=1` to avoid bundling macOS extended attributes.

## Documentation

- [Changelog](CHANGELOG.md) ([简体中文](CHANGELOG.zh-CN.md))
- [Contributing Guide](CONTRIBUTING.md) ([简体中文](CONTRIBUTING.zh-CN.md))
- [Security Policy](SECURITY.md) ([简体中文](SECURITY.zh-CN.md))
- [Code of Conduct](CODE_OF_CONDUCT.md) ([简体中文](CODE_OF_CONDUCT.zh-CN.md))
- [Release Checklist](RELEASE_CHECKLIST.md) ([简体中文](RELEASE_CHECKLIST.zh-CN.md))

## License

This project is licensed under the [MIT License](LICENSE).
