#!/bin/bash
# XcodeGen 生成正规 Xcode 工程，xcodebuild 编译组装未签名 IPA。
# 不再 swiftc 直编+手工组装 .app（v1 黑屏/图标占位、v2 白屏的教训）。
# 在 macOS（GitHub Actions macos runner）上运行，需 xcodegen。
set -euo pipefail
cd "$(dirname "$0")"

# 图标：仓库里存 base64 文本（方便文本方式推送），构建时还原
if [ ! -f Assets.xcassets/AppIcon.appiconset/icon-1024.png ]; then
  base64 -D -i icon-1024.png.b64 -o Assets.xcassets/AppIcon.appiconset/icon-1024.png
fi

# 网页资源：index.html 只用仓库内置版，绝不同步线上。
# 线上 /nasdaq/ 是 Hexo 主题包裹页（article-container 里嵌完整文档，
# /js、/css 绝对路径在本地服务全 404），v3 真机空白就是它覆盖进包。
# 更新页面 = 更新仓库 web/index.html 再推。limits.json 是裸 JSON，可同步。
if curl -fsSL --max-time 30 "https://adh1cu.github.io/nasdaq/limits.json" -o /tmp/live-limits.json \
   && grep -q '"funds"' /tmp/live-limits.json; then
  cp /tmp/live-limits.json web/limits.json
  echo "web/limits.json synced from live site"
fi

# 编译前核查：生命周期/入口/图标/资源/最低系统，不过不编译
python3 scripts/preflight.py

command -v xcodegen >/dev/null || { echo "缺 xcodegen，先 brew install xcodegen"; exit 1; }
xcodegen generate

rm -rf build NasdaqDCA-unsigned.ipa
xcodebuild \
  -project NasdaqDCA.xcodeproj \
  -scheme NasdaqDCA \
  -configuration Release \
  -sdk iphoneos \
  -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  build

APP="build/Build/Products/Release-iphoneos/NasdaqDCA.app"
test -d "$APP"

# 打包前核查 bundle 内容，缺件直接失败，不交黑屏包
for f in NasdaqDCA Info.plist Assets.car web/index.html web/limits.json; do
  test -e "$APP/$f" || { echo "bundle 缺 $f"; exit 1; }
done
# 包内页面必须是纳指页本身，不是 Hexo 包裹页（v3 空白根因）
grep -q "<title>纳指定投管家" "$APP/web/index.html" || { echo "bundle index.html 不是纳指页"; exit 1; }
if grep -q "article-container" "$APP/web/index.html"; then
  echo "bundle index.html 是 Hexo 包裹页，拒绝打包"; exit 1
fi
/usr/libexec/PlistBuddy -c "Print :UIApplicationSceneManifest" "$APP/Info.plist" >/dev/null
/usr/libexec/PlistBuddy -c "Print :CFBundleIconName" "$APP/Info.plist"
file "$APP/NasdaqDCA"

if [ -n "${GITHUB_RUN_NUMBER:-}" ]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $GITHUB_RUN_NUMBER" "$APP/Info.plist"
fi

# ad-hoc 签名（无证书），自签工具重签即可
codesign --force --sign - --timestamp=none "$APP" || true

mkdir -p build/Payload
cp -R "$APP" build/Payload/
(cd build && zip -qry ../NasdaqDCA-unsigned.ipa Payload)
unzip -l NasdaqDCA-unsigned.ipa
ls -la NasdaqDCA-unsigned.ipa
