#!/usr/bin/env bash
# NasTune · 本地 Mac 一键生成工程并构建未签名 IPA
# 用法：./scripts/build_unsigned.sh [Release|AppStore]
# 前置：macOS + Xcode 15+ + XcodeGen（brew install xcodegen）
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

CONFIG="${1:-Release}"
SCHEME="NasTune"

case "$CONFIG" in
  Release|AppStore) ;;
  *) echo "用法: $0 [Release|AppStore]"; exit 2 ;;
esac

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "未找到 xcodegen，正在安装..."
  brew install xcodegen
fi

echo "==> 生成 Xcode 工程"
xcodegen generate --spec project.yml

echo "==> 校验工程"
xcodebuild -list -project NasTune.xcodeproj >/dev/null
echo "    工程校验通过"

echo "==> 归档（未签名，$CONFIG）"
rm -rf build/NasTune.xcarchive build/Payload build/NasTune-unsigned.ipa
xcodebuild \
  -project NasTune.xcodeproj \
  -scheme "$SCHEME" \
  -configuration "$CONFIG" \
  -sdk iphoneos \
  -derivedDataPath build/DerivedData \
  -archivePath build/NasTune.xcarchive \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  EXPANDED_CODE_SIGN_IDENTITY="" \
  PROVISIONING_PROFILE_SPECIFIER="" \
  DEVELOPMENT_TEAM="" \
  clean archive

APP=$(find build/NasTune.xcarchive/Products/Applications -maxdepth 1 -type d -name '*.app' | head -1)
if [ -z "$APP" ]; then
  echo "错误：archive 内未找到 .app" >&2
  exit 1
fi

echo "==> 打包 IPA"
mkdir -p build/Payload
cp -R "$APP" build/Payload/
(cd build && zip -qry NasTune-unsigned.ipa Payload)

echo "==> 完成"
ls -lh build/NasTune-unsigned.ipa
echo "产物：$ROOT/build/NasTune-unsigned.ipa"
echo "注意：未签名 IPA 需经 AltStore / Sideloadly / Xcode 用免费签名重签后才能装真机。"
