# 纳指管家 iOS 壳

WKWebView 封装 `web/index.html`（与 https://adh1cu.github.io/nasdaq/ 同版，脱敏版）。

- App 内本地 HTTP 服务固定 `127.0.0.1:18765`，origin 不变，localStorage（持仓/主题/快照）持久化。
- `/limits.json` 优先拉线上最新版，失败回退 bundle 内置版。
- 新闻外链跳 Safari；备份导出走系统分享面板；截图导入走系统相册/相机/文件选择。
- OCR（Tesseract.js）首次使用需联网加载 CDN，与网页版一致。

构建：GitHub Actions `macos-15` 装 XcodeGen，`project.yml` 生成正规 Xcode 工程，`xcodebuild` 编译（编译前跑 `scripts/preflight.py` 核查生命周期/图标/资源），
产物未签名 `NasdaqDCA-unsigned.ipa` 挂在 Release 上，自签侧载。
Bundle ID：`com.adh1cu.nasdaq-dca`，最低 iOS 16。
