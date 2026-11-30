#!/bin/bash
# Reloc v1.0.7 一键产出未签名 IPA（需 macOS + Xcode + XcodeGen）
# 用法：bash build_ipa.sh /path/to/Reloc        （不带参数则默认当前目录）
set -euo pipefail

REPO="${1:-$PWD}"
cd "$REPO"

[ -f project.yml ] || { echo "[x] 这里不是 Reloc 仓库根目录（缺 project.yml）"; exit 1; }

echo "[1/5] 检查工具链"
command -v xcodebuild >/dev/null || { echo "[x] 缺 xcodebuild：请安装 Xcode 15+"; exit 1; }
command -v xcodegen   >/dev/null || { echo "[x] 缺 xcodegen：brew install xcodegen"; exit 1; }
xcodebuild -version

echo "[2/5] 检查 MFi-v3 凭据（缺失不影响编译，但运行时鉴权要它）"
for f in Reloc/Resources/MFi/certificate.p7b Reloc/Resources/MFi/identity.pk8; do
  if [ -f "$f" ]; then echo "  ok  $f"; else echo "  !!  缺失 $f （自行准备合法 MFi-v3 凭据）"; fi
done

echo "[3/5] 生成工程"
rm -rf Reloc.xcodeproj.tmp
xcodegen generate

echo "[4/5] 编译 Release-iphoneos（关闭签名）"
rm -rf build/DerivedData build/Payload build/Reloc.ipa
xcodebuild build \
  -project Reloc.xcodeproj \
  -scheme Reloc \
  -configuration Release \
  -sdk iphoneos \
  -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=NO

APP="build/DerivedData/Build/Products/Release-iphoneos/Reloc.app"
[ -d "$APP" ] || { echo "[x] 未找到产物 $APP"; exit 1; }

echo "[5/5] 打包 Payload/Reloc.app -> Reloc-unsigned.ipa"
mkdir -p build/Payload
ditto "$APP" build/Payload/Reloc.app
( cd build && zip -qr Reloc-unsigned.ipa Payload )
rm -rf build/Payload

echo
echo "产物: $REPO/build/Reloc-unsigned.ipa"
ls -lh build/Reloc-unsigned.ipa
shasum -a 256 build/Reloc-unsigned.ipa
/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Info.plist" 2>/dev/null | sed 's/^/BundleID: /'
echo "BundleID 应为 dev.reloc.ios；未签名 ipa 需自签后安装（Sideloadly / AltStore / 自有证书）。"
