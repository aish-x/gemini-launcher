# Release Checklist

**English** | [简体中文](RELEASE_CHECKLIST.zh-CN.md)

This repository has been prepared with open-source governance files, the self-contained approval engine, bilingual documentation, and privacy redaction.

## Pre-Release & Publishing Steps

1. Review all workspace files and diffs to ensure no personal email addresses, real names, local usernames, hostnames, `.DS_Store` files, or real runtime logs are included.
2. Initialize or push to the target Git repository using a noreply commit email address.
3. Enable **Private Vulnerability Reporting** on the hosting platform (matching `SECURITY.md`).
4. Verify that macOS CI (`.github/workflows/ci.yml`) passes all checks: shell/plist linting, SPDX license headers, iconset generation, Universal (`arm64` + `x86_64`) build, EN/ZH `--self-test` unit tests, and privacy scans.
5. Tag and push a release version (for example `git tag v1.14 && git push origin v1.14`)—or manually run `.github/workflows/release.yml`—to automatically build and publish the Universal `.dmg`, `.zip`, and `SHA256SUMS.txt` assets to GitHub Releases.
6. If distributing manual source or prebuilt archives on macOS, set `COPYFILE_DISABLE=1` to omit extended attributes and publish `shasum -a 256` checksums.
