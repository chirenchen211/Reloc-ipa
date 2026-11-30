#!/bin/bash
# Reloc v1.0.7 —— 在 macOS 上产出「已签名、可真机直装」的 ipa
#
# 前置：
#   1. Xcode 15+（xcode-select -p 指向它）
#   2. brew install xcodegen
#   3. 已把开发者证书 .p12 导入登录钥匙串，且系统里有对应 .mobileprovision
#      （或者把 p12 / mobileprovision 路径作为参数传进来，脚本会临时导入独立钥匙串）
#
# 用法：
#   bash build_signed_ipa.sh                                  # 用已装好的证书
#   bash build_signed_ipa.sh cert.p12 pass1234 profile.mobileprovision TEAMID
#
set -euo pipefail

REPO="${REPO_ROOT:-$PWD}"
P12="${1:-}"
P12_PASS="${2:-}"
PROFILE="${3:-}"
TEAM="${4:-${DEV_TEAM_ID:-}}"

APP_NAME="Reloc"
BUNDLE_ID="dev.reloc.ios"
OUT="build/Reloc-signed.ipa"

cd "$REPO"
[ -f project.yml ] || { echo "[x] 不在 Reloc 仓库根目录（缺 project.yml）"; exit 1; }
command -v xcodebuild >/dev/null || { echo "[x] 缺 xcodebuild：先装 Xcode 15+"; exit 1; }
command -v xcodegen   >/dev/null || { echo "[x] 缺 xcodegen：brew install xcodegen"; exit 1; }

echo "== 工具链 =="
xcodebuild -version
xcodegen --version

KEYCHAIN=""
cleanup() {
  if [ -n "$KEYCHAIN" ]; then
    security delete-keychain "$KEYCHAIN" 2>/dev/null || true
  fi
}
trap cleanup EXIT

if [ -n "$P12" ]; then
  echo "== 临时钥匙串导入证书 =="
  [ -f "$P12" ] || { echo "[x] 找不到 $P12"; exit 1; }
  KEYCHAIN="$RUNNER_TEMP/app-signing-$RANDOM.keychain-db"
  KEYCHAIN_PASS="reloc-$(uuidgen)"
  security create-keychain -p "$KEYCHAIN_PASS" "$KEYCHAIN"
  security set-keychain-settings -lut 900 "$KEYCHAIN"
  security unlock-keychain -p "$KEYCHAIN_PASS" "$KEYCHAIN"
  security import "$P12" -k "$KEYCHAIN" -P "$P12_PASS" -T /usr/bin/codesign -T /usr/bin/security
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KEYCHAIN_PASS" "$KEYCHAIN" >/dev/null
  security list-keychains -d user -s "$KEYCHAIN" login.keychain-db
fi

if [ -n "$PROFILE" ]; then
  echo "== 安装描述文件 =="
  [ -f "$PROFILE" ] || { echo "[x] 找不到 $PROFILE"; exit 1; }
  mkdir -p ~/Library/MobileDevice/Provisioning\ Profiles
  cp "$PROFILE" ~/Library/MobileDevice/Provisioning\ Profiles/
fi

echo "== 可用签名身份 =="
security find-identity -v -p codesigning || true

if [ -z "$TEAM" ]; then
  echo "[!] 没给 TEAM_ID，尝试从证书推断"
  TEAM=$(security find-identity -v -p codesigning | sed -n 's/.*"\(.*\):.*(\([A-Z0-9]\{10\}\))".*/\2/p' | head -n1 || true)
  [ -n "$TEAM" ] || { echo "[x] 推断失败，请把 10 位 Team ID 作为第 4 个参数传入"; exit 1; }
fi
echo "TEAM_ID=$TEAM"

echo "== 生成工程 =="
xcodegen generate

echo "== archive =="
rm -rf build/Reloc.xcarchive build/export
xcodebuild archive \
  -project Reloc.xcodeproj \
  -scheme Reloc \
  -configuration Release \
  -sdk iphoneos \
  -archivePath build/Reloc.xcarchive \
  -derivedDataPath build/DerivedData \
  DEVELOPMENT_TEAM="$TEAM" \
  CODE_SIGN_STYLE=Manual \
  PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID" \
  ENABLE_BITCODE=NO

echo "== exportArchive =="
mkdir -p build/export
sed "s/__TEAM_ID__/$TEAM/" ExportOptions.plist > build/ExportOptions.plist
xcodebuild -exportArchive \
  -archivePath build/Reloc.xcarchive \
  -exportPath build/export \
  -exportOptionsPlist build/ExportOptions.plist \
  -allowProvisioningUpdates

IPA=$(find build/export -maxdepth 1 -name '*.ipa' | head -n1)
[ -n "$IPA" ] || { echo "[x] 导出目录没有 ipa"; exit 1; }
mkdir -p build
cp "$IPA" "$OUT"

echo
echo "产物: $PWD/$OUT"
ls -lh "$OUT"
shasum -a 256 "$OUT"
echo
echo "真机安装：Xcode → Window → Devices and Simulators → 拖入 ipa；或 Apple Configurator / iMazing。"
echo "免费开发者证书 7 天需重签；付费账号 1 年。"
