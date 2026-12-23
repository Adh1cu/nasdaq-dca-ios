# 构建步骤（需浏览器/GitHub 网页操作，连接器无建仓权限）

1. 以 Adh1cu 登录 GitHub，新建公开仓库 `nasdaq-dca-ios`（公开仓 macOS Actions 免费；内容为已公开的脱敏版）。
2. 上传本目录全部文件到 main（保持目录结构，含 `.github/workflows/build-ios.yml`；网页上传若漏隐藏目录，单独在网页新建该文件粘贴内容）。
3. push 到 main 自动触发 workflow；或 Actions 页手动 Run workflow。
4. 构建成功后 Release `ipa-<run号>` 里下载 `NasdaqDCA-unsigned.ipa`，发用户自签侧载。
5. 若编译报错，把 Actions 日志发回修。
