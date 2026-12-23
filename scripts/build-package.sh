#!/bin/bash
# SPDX-License-Identifier: MIT
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
out_dir="${1:-$root/dist}"
app_name="Gemini Multi-Instance.app"
sign_identity="${CODESIGN_IDENTITY:--}"
version="$(/usr/bin/plutil -extract CFBundleShortVersionString raw -o - "$root/Info.plist")"
tag_version="${RELEASE_VERSION:-v$version}"
clean_version="${tag_version#v}"

mkdir -p "$out_dir"
stage="$(mktemp -d "${TMPDIR:-/tmp}/gemini-pkg.XXXXXX")"
trap 'rm -rf "$stage"' EXIT

bundle="$stage/$app_name"
mkdir -p "$bundle/Contents/MacOS" \
  "$bundle/Contents/Resources/en.lproj" \
  "$bundle/Contents/Resources/zh-Hans.lproj"

cp "$root/AutoAllowEngine.swift" "$stage/main.swift"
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

# Build Universal binary (arm64 + x86_64) for Apple Silicon and Intel Macs
/usr/bin/swiftc -O -target arm64-apple-macos13.0 -D GEMINI_LAUNCHER \
  "$stage/main.swift" "$root/CloneManager.swift" "$root/Launcher.swift" "$root/ApprovalAudit.swift" \
  -o "$stage/GeminiInstanceLauncher-arm64"

/usr/bin/swiftc -O -target x86_64-apple-macos13.0 -D GEMINI_LAUNCHER \
  "$stage/main.swift" "$root/CloneManager.swift" "$root/Launcher.swift" "$root/ApprovalAudit.swift" \
  -o "$stage/GeminiInstanceLauncher-x86_64"

/usr/bin/lipo -create \
  "$stage/GeminiInstanceLauncher-arm64" \
  "$stage/GeminiInstanceLauncher-x86_64" \
  -output "$bundle/Contents/MacOS/GeminiInstanceLauncher"

/usr/bin/lipo -info "$bundle/Contents/MacOS/GeminiInstanceLauncher"
/usr/bin/plutil -lint "$bundle/Contents/Info.plist"

# Run self-tests in both English and Simplified Chinese
GEMINI_LAUNCHER_LANG=en "$bundle/Contents/MacOS/GeminiInstanceLauncher" --self-test
GEMINI_LAUNCHER_LANG=zh "$bundle/Contents/MacOS/GeminiInstanceLauncher" --self-test

/usr/bin/codesign --force --sign "$sign_identity" "$bundle"
/usr/bin/codesign --verify --strict "$bundle"

zip_name="Gemini-Multi-Instance-${clean_version}-universal.zip"
dmg_name="Gemini-Multi-Instance-${clean_version}-universal.dmg"

COPYFILE_DISABLE=1 /usr/bin/ditto -c -k --keepParent "$bundle" "$out_dir/$zip_name"

dmg_root="$stage/dmg-root"
mkdir -p "$dmg_root"
cp -R "$bundle" "$dmg_root/"
ln -s /Applications "$dmg_root/Applications"

/usr/bin/hdiutil create \
  -volname "Gemini Multi-Instance" \
  -srcfolder "$dmg_root" \
  -ov -format UDZO \
  "$out_dir/$dmg_name" >/dev/null

(
  cd "$out_dir"
  /usr/bin/shasum -a 256 "$zip_name" "$dmg_name" > SHA256SUMS.txt
)

ls -lh "$out_dir/$zip_name" "$out_dir/$dmg_name" "$out_dir/SHA256SUMS.txt"
