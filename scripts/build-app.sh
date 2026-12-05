#!/usr/bin/env bash
# Builds "Axioo Panel.app" (x86_64, macOS 13+) and a zip for distribution.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="${VERSION:-1.1.0}"
OUT="${ROOT}/build/app"
APP="${OUT}/Axioo Panel.app"
CONTENTS="${APP}/Contents"

if ! xcrun --find swiftc >/dev/null 2>&1 && [ -d /Library/Developer/CommandLineTools ]; then
  export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi

rm -rf "${OUT}"
mkdir -p "${CONTENTS}/MacOS" "${CONTENTS}/Resources" "${OUT}/icon.iconset"

echo "==> Compiling UVC C bridge"
xcrun clang -O2 -target x86_64-apple-macos13.0 \
  -c "${ROOT}/app/Sources/UVCBridge.c" \
  -o "${OUT}/UVCBridge.o"

echo "==> Compiling Swift sources"
xcrun swiftc -O -swift-version 5 -parse-as-library \
  -target x86_64-apple-macos13.0 \
  -import-objc-header "${ROOT}/app/Sources/UVCBridge.h" \
  -framework SwiftUI -framework AppKit -framework IOKit -framework ServiceManagement -framework CoreMediaIO \
  "${OUT}/UVCBridge.o" \
  "${ROOT}"/app/Sources/*.swift \
  -o "${CONTENTS}/MacOS/AxiooPanel"

echo "==> Generating app icon"
xcrun swift "${ROOT}/scripts/make-icon.swift" "${OUT}/icon_1024.png" >/dev/null
for s in 16 32 128 256 512; do
  sips -z "${s}" "${s}" "${OUT}/icon_1024.png" --out "${OUT}/icon.iconset/icon_${s}x${s}.png" >/dev/null
  d=$((s * 2))
  sips -z "${d}" "${d}" "${OUT}/icon_1024.png" --out "${OUT}/icon.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "${OUT}/icon.iconset" -o "${CONTENTS}/Resources/AppIcon.icns"

cat > "${CONTENTS}/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>id</string>
  <key>CFBundleDisplayName</key><string>Axioo Panel</string>
  <key>CFBundleExecutable</key><string>AxiooPanel</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIdentifier</key><string>io.github.cutefishaep.AxiooPanel</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>Axioo Panel</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>cutefishaep</string>
</dict>
</plist>
PLIST
plutil -lint "${CONTENTS}/Info.plist"

echo "==> Ad-hoc signing"
xattr -cr "${APP}"
codesign --force --deep --sign - --timestamp=none "${APP}"
codesign --verify --deep --strict --verbose=2 "${APP}"

echo "==> Packaging"
(cd "${OUT}" && ditto -c -k --sequesterRsrc --keepParent "Axioo Panel.app" "AxiooPanel-${VERSION}.zip")
rm -rf "${OUT}/icon.iconset" "${OUT}/UVCBridge.o"
ls -lh "${OUT}"
