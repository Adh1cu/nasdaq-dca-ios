#!/bin/bash
# 无 Xcode 工程文件构建：swiftc 直编 + 手工组装 .app + zip 成未签名 IPA。
# 在 macOS（GitHub Actions macos runner）上运行。
set -euo pipefail
cd "$(dirname "$0")"

APP="build/Payload/NasdaqDCA.app"
rm -rf build NasdaqDCA-unsigned.ipa
mkdir -p "$APP/web"

# 图标：仓库里存 base64 文本（方便文本方式推送），构建时还原
if [ ! -f Assets.xcassets/AppIcon.appiconset/icon-1024.png ]; then
  base64 -D -i icon-1024.png.b64 -o Assets.xcassets/AppIcon.appiconset/icon-1024.png
fi

# 网页资源：优先同步线上最新版，拉不到用仓库内置版
if curl -fsSL --max-time 30 "https://adh1cu.github.io/nasdaq/" -o /tmp/live-index.html \
   && grep -q "纳指" /tmp/live-index.html; then
  cp /tmp/live-index.html web/index.html
  echo "web/index.html synced from live site"
fi
if curl -fsSL --max-time 30 "https://adh1cu.github.io/nasdaq/limits.json" -o /tmp/live-limits.json \
   && grep -q '"funds"' /tmp/live-limits.json; then
  cp /tmp/live-limits.json web/limits.json
  echo "web/limits.json synced from live site"
fi
cp web/index.html web/limits.json "$APP/web/"
cp Info.plist "$APP/Info.plist"
if [ -n "${GITHUB_RUN_NUMBER:-}" ]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $GITHUB_RUN_NUMBER" "$APP/Info.plist"
fi

SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
xcrun -sdk iphoneos swiftc \
  -parse-as-library \
  -target arm64-apple-ios16.0 \
  -sdk "$SDK" \
  -O \
  -o "$APP/NasdaqDCA" \
  Sources/*.swift

xcrun actool Assets.xcassets \
  --compile "$APP" \
  --platform iphoneos \
  --minimum-deployment-target 16.0 \
  --app-icon AppIcon \
  --target-device iphone \
  --target-device ipad \
  --output-partial-info-plist build/actool-partial.plist > /dev/null

# ad-hoc 签名（无证书），自签工具重签即可
codesign --force --sign - --timestamp=none "$APP" || true

(cd build && zip -qry ../NasdaqDCA-unsigned.ipa Payload)
ls -la NasdaqDCA-unsigned.ipa
