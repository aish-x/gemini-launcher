#!/bin/bash
# SPDX-License-Identifier: MIT
set -euo pipefail

root="$(cd "$(dirname "$0")" && pwd)"
apps="${INSTALL_DIR:-/Applications}"
app_name="Gemini Multi-Instance.app"
legacy_names=("Gemini 多开助手.app" "Gemini 启动器.app")
target="$apps/$app_name"
identifier=local.gemini-instance-launcher
sign_identity="${CODESIGN_IDENTITY:--}"
mkdir -p "$apps"
stage="$(mktemp -d "$apps/.gemini-multi-instance.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
bundle="$stage/$app_name"

mkdir -p "$bundle/Contents/MacOS" \
  "$bundle/Contents/Resources/en.lproj" \
  "$bundle/Contents/Resources/zh-Hans.lproj"
engine_source="${ENGINE_SWIFT:-${MAIN_SWIFT:-}}"
if [[ -z "$engine_source" ]]; then
  for candidate in "$root/AutoAllowEngine.swift" "$root/main.swift" "$root"/../*auto-allow.swift; do
    if [[ -f "$candidate" ]]; then
      engine_source="$candidate"
      break
    fi
  done
fi
if [[ -z "$engine_source" || ! -f "$engine_source" ]]; then
  printf 'Missing engine source file. Place AutoAllowEngine.swift in the repository root or set ENGINE_SWIFT.\n' >&2
  exit 1
fi
cp "$engine_source" "$stage/main.swift"
cp "$root/Info.plist" "$bundle/Contents/Info.plist"
cat > "$bundle/Contents/Resources/en.lproj/InfoPlist.strings" <<'EOF'
"CFBundleDisplayName" = "Gemini Multi-Instance";
"CFBundleName" = "Gemini Multi-Instance";
EOF
cat > "$bundle/Contents/Resources/zh-Hans.lproj/InfoPlist.strings" <<'EOF'
"CFBundleDisplayName" = "Gemini 多开助手";
"CFBundleName" = "Gemini 多开助手";
EOF

/usr/bin/swift "$root/DrawLauncherIcon.swift" "$stage/LauncherIcon.iconset"
/usr/bin/iconutil -c icns "$stage/LauncherIcon.iconset" -o "$bundle/Contents/Resources/LauncherIcon.icns"

swiftc_args=(-O -target "$(uname -m)-apple-macos13.0" -D GEMINI_LAUNCHER)
if [[ -n "${SWIFT_MODULE_CACHE:-}" ]]; then
  swiftc_args+=(-module-cache-path "$SWIFT_MODULE_CACHE")
fi
/usr/bin/swiftc "${swiftc_args[@]}" \
  "$stage/main.swift" "$root/CloneManager.swift" "$root/Launcher.swift" "$root/ApprovalAudit.swift" \
  -o "$bundle/Contents/MacOS/GeminiInstanceLauncher"

/usr/bin/plutil -lint "$bundle/Contents/Info.plist"
GEMINI_LAUNCHER_LANG=en "$bundle/Contents/MacOS/GeminiInstanceLauncher" --self-test
GEMINI_LAUNCHER_LANG=zh "$bundle/Contents/MacOS/GeminiInstanceLauncher" --self-test
/usr/bin/codesign --force --sign "$sign_identity" "$bundle"
/usr/bin/codesign --verify --strict "$bundle"

if /usr/bin/pgrep -x GeminiInstanceLauncher >/dev/null; then
  printf 'Quit Gemini Multi-Instance before installing an update.\n' >&2
  exit 1
fi

if [[ -e "$target" ]]; then
  installed="$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "$target/Contents/Info.plist" || true)"
  if [[ "$installed" != "$identifier" || -L "$target" ]]; then
    printf 'Destination is occupied by a different app: %s\n' "$target" >&2
    exit 1
  fi
  mv "$target" "$stage/previous.app"
fi

migrated_paths=()
for legacy_name in "${legacy_names[@]}"; do
  legacy_target="$apps/$legacy_name"
  if [[ "$legacy_target" != "$target" && -e "$legacy_target" && ! -L "$legacy_target" ]]; then
    legacy_id="$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "$legacy_target/Contents/Info.plist" 2>/dev/null || true)"
    if [[ "$legacy_id" == "$identifier" ]]; then
      idx="${#migrated_paths[@]}"
      mv "$legacy_target" "$stage/legacy-$idx.app"
      migrated_paths+=("$stage/legacy-$idx.app")
    fi
  fi
done

if ! mv "$bundle" "$target"; then
  if [[ -d "$stage/previous.app" ]]; then mv "$stage/previous.app" "$target"; fi
  exit 1
fi

register=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
for legacy_stage in "${migrated_paths[@]}"; do
  "$register" -u "$legacy_stage" >/dev/null 2>&1 || true
done
"$register" -f "$target"

# Ad-hoc signing generates a new CDHash on each build, causing macOS TCC to reject stale
# Accessibility entries even when they still look enabled in System Settings.
if [[ "$sign_identity" == "-" && "${SKIP_TCC_RESET:-0}" != "1" ]]; then
  /usr/bin/tccutil reset Accessibility "$identifier" >/dev/null 2>&1 || true
fi

printf 'Installed: %s\n' "$target"
