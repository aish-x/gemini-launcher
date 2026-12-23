# Security Policy

**English** | [简体中文](SECURITY.zh-CN.md)

## Security Boundaries

- **Accessibility Auto-Approval Scope**: Active only when the user explicitly grants Accessibility permission, enables auto-allow for a specific instance, and has not paused automation. Skips `AXSheet`, `AXDialog`, `AXMenu`, `AXWebArea`, and sidebars, and enforces a built-in blocklist that refuses to click delete, remove, quit, sign-in, System Settings, and payment/transfer confirmations.
- **Clone Lifecycle Protection**: Creating, upgrading, and deleting clones enforce a strict numeric allowlist (`2...99`), Bundle ID verification (`com.google.GeminiMacOS.clone<N>`), and symlink checks. All external tools are invoked via argument arrays (never shell string interpolation), and modifying or deleting the original `Gemini.app` is hard-coded as forbidden. Deletion requires explicit confirmation and moves bundles to Trash by default.
- **Local Audit Log Privacy & Permissions**: The log directory uses `0700` permissions and log files use `0600` permissions, opened with `O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC | O_NOFOLLOW` to prevent cross-user reads and symlink writes. Action fields store redacted categories rather than raw command arguments or file paths, and all managed logs can be cleared in one click.
- **Path Traversal Prevention**: Both instance names and log filenames are validated against a strict allowlist (`Gemini` or positive integer `Gemini-<N>`).

## Reporting a Vulnerability

If you discover a permission bypass, accidental approval of a high-risk prompt, path-handling flaw, or unintended sensitive data logging, please do **not** post raw `.jsonl` logs, local usernames, or full home directory paths in a public Issue. Instead, submit minimal reproduction steps and impact details via the repository's **Private Vulnerability Reporting** feature.
