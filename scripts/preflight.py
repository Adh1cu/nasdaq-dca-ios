#!/usr/bin/env python3
"""编译前核查：生命周期/入口/图标/资源/最低系统，任一不过直接失败。
黑屏教训：手工组装漏件是静默的，preflight 必须在编译前拦住。"""
import json
import plistlib
import struct
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
errors = []


def check(cond, msg):
    print(("OK  " if cond else "FAIL") + " " + msg)
    if not cond:
        errors.append(msg)


# project.yml 关键字段
yml = (ROOT / "project.yml").read_text(encoding="utf-8")
for needle in ["name: NasdaqDCA", "type: application", "platform: iOS",
               'deploymentTarget: "16.0"', "path: Sources",
               "path: Assets.xcassets", "path: web", "type: folder",
               "INFOPLIST_FILE: Info.plist",
               "ASSETCATALOG_COMPILER_APPICON_NAME: AppIcon",
               "com.adh1cu.nasdaq-dca"]:
    check(needle in yml, f"project.yml 含 {needle}")

# Info.plist：Scene 清单、图标名、最低系统、ATS 本机放行
with open(ROOT / "Info.plist", "rb") as f:
    info = plistlib.load(f)
check(info.get("CFBundleIdentifier") == "com.adh1cu.nasdaq-dca", "Bundle ID 一致")
check(info.get("CFBundleExecutable") == "NasdaqDCA", "可执行文件名 NasdaqDCA")
check(info.get("CFBundleIconName") == "AppIcon", "CFBundleIconName=AppIcon")
check(info.get("MinimumOSVersion") == "16.0", "MinimumOSVersion 16.0")
check(info.get("UILaunchScreen", {}).get("UIColorName") == "LaunchColor",
      "启动屏 LaunchColor")
scene = (info.get("UIApplicationSceneManifest", {})
         .get("UISceneConfigurations", {})
         .get("UIWindowSceneSessionRoleApplication", [{}])[0])
check(scene.get("UISceneDelegateClassName") == "SceneDelegate",
      "Scene 清单指向 SceneDelegate")
ats = info.get("NSAppTransportSecurity", {})
check(ats.get("NSAllowsLocalNetworking") is True, "ATS 允许本机网络")

# Swift 入口与生命周期、错误提示层
swift = (ROOT / "Sources/AppDelegate.swift").read_text(encoding="utf-8")
for needle in ["@main", "@objc(SceneDelegate)", "UIWindowSceneDelegate",
               "makeKeyAndVisible", "statusLabel", "watchdog"]:
    check(needle in swift, f"AppDelegate.swift 含 {needle}")

# 图标资产：1024 PNG 真实存在且尺寸对
icon = ROOT / "Assets.xcassets/AppIcon.appiconset/icon-1024.png"
check(icon.exists() and icon.stat().st_size > 1000, "icon-1024.png 存在")
if icon.exists():
    data = icon.read_bytes()[:24]
    ok = data[:8] == b"\x89PNG\r\n\x1a\n" and struct.unpack(">II", data[16:24]) == (1024, 1024)
    check(ok, "icon-1024.png 是 1024x1024 PNG")
contents = json.loads((ROOT / "Assets.xcassets/AppIcon.appiconset/Contents.json")
                      .read_text(encoding="utf-8"))
check(any(i.get("filename") == "icon-1024.png" for i in contents["images"]),
      "AppIcon Contents.json 引用 icon-1024.png")

# web 资源
index = ROOT / "web/index.html"
limits = ROOT / "web/limits.json"
check(index.exists() and index.stat().st_size > 10000, "web/index.html 存在且非空壳")
html = index.read_text(encoding="utf-8", errors="ignore")
check("<title>纳指定投管家" in html, "web/index.html 标题是纳指定投管家")
# v3 空白根因：线上 Hexo 包裹页覆盖进包，grep「纳指」拦不住
check("article-container" not in html and "Adh1cu 的博客" not in html,
      "web/index.html 不是 Hexo 包裹页")
build_sh = (ROOT / "build.sh").read_text(encoding="utf-8")
check("live-index" not in build_sh, "build.sh 不同步线上 index.html")
check(ats.get("NSExceptionDomains", {}).get("127.0.0.1", {})
      .get("NSExceptionAllowsInsecureHTTPLoads") is True,
      "ATS 127.0.0.1 例外域放行")
check(limits.exists() and '"funds"' in limits.read_text(encoding="utf-8"),
      "web/limits.json 含 funds")

if errors:
    print(f"\npreflight 失败 {len(errors)} 项，不编译。")
    sys.exit(1)
print("\npreflight 全部通过。")
