# Contributing Guide

**English** | [简体中文](CONTRIBUTING.zh-CN.md)

Thank you for contributing to this project. Please review the guidelines below before submitting code or documentation changes.

## Branch & Commit Conventions

- Create a dedicated branch from `main` for each change and keep commits focused on a single purpose.
- Use Conventional Commits prefixes (such as `feat:`, `fix:`, `chore:`, `docs:`, `test:`).
- Never include real names, personal email addresses, local usernames, hostnames, or real conversation titles in commit messages, test fixtures, or screenshots.

## Pre-Submission Checklist

1. Ensure every new or modified `.swift` file and `install.sh` retains the `SPDX-License-Identifier: MIT` header at the top.
2. Use neutral placeholder text in test fixtures (such as `Workspace`, `List Windows`, `/path/to/workspace`) with no personal paths or private session titles.
3. Run the built-in `--self-test` suite and icon generation script on macOS to verify all approval engine, clone management, and audit log tests pass.
4. Confirm no `.app`, `.icns`, `.jsonl`, or macOS `._*` / `.DS_Store` metadata files are staged.
