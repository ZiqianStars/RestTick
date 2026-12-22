#!/bin/bash
# 构建 RestTick.app（SwiftPM + 手动组装 App Bundle）
#
# Resources/Info.plist 只是模板：每次构建都会删除 dist/RestTick.app 并重新复制它，
# 再写入自动生成的版本信息（不要直接改 dist/RestTick.app/Contents/Info.plist）。
#   版本号 CFBundleShortVersionString ← 最近的 git tag（v1.1.0 → 1.1.0），
#                                     没有 tag 时回退模板里的值并提示；
#   构建号 CFBundleVersion            ← git rev-list --count HEAD。
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"

# 只有 CommandLineTools（未装完整 Xcode）时，新版 SDK 的 SwiftUI 把 @State 等实现为宏，
# 但工具链未附带 SwiftUIMacros 插件；退回随附的旧 SDK 以属性包装器形式编译。
if xcode-select -p 2>/dev/null | grep -q CommandLineTools; then
    for sdk in \
        /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk \
        /Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk; do
        if [ -d "$sdk" ]; then
            export SDKROOT="$sdk"
            echo "使用 SDK：$sdk"
            break
        fi
    done
fi

swift build -c "$CONFIG"

BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"
APP="dist/RestTick.app"
PLIST="$APP/Contents/Info.plist"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/RestTick" "$APP/Contents/MacOS/RestTick"
cp Resources/Info.plist "$PLIST"
cp -R Resources/Backgrounds "$APP/Contents/Resources/Backgrounds"

# 版本号取最近的 git tag；没有 tag 时沿用模板里的版本并明确提示。
VERSION_FROM_TAG=1
TAG=$(git describe --tags --abbrev=0 2>/dev/null || true)
if [ -n "$TAG" ]; then
    VERSION="${TAG#v}"
else
    VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)
    VERSION_FROM_TAG=0
    echo "提示：当前仓库没有 git tag，版本号回退为模板值 ${VERSION}；发版前执行 git tag v1.1.0 可自动生成版本号。"
fi

# 构建号取提交数，每次提交都会自增。
BUILD=$(git rev-list --count HEAD 2>/dev/null || true)
if [ -z "$BUILD" ]; then
    BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" Resources/Info.plist)
    echo "提示：无法读取 git 提交数，构建号回退为模板值 ${BUILD}。"
fi

/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION}" "$PLIST" >/dev/null
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${BUILD}" "$PLIST" >/dev/null

# Ad-hoc 签名，保证菜单栏 App 在本地稳定运行（必须在写入版本信息之后签）
if ! codesign --force --sign - "$APP" >/dev/null 2>&1; then
    echo "提示：codesign 失败，可忽略（仍可直接运行）"
fi

echo "构建完成：$PWD/$APP"
if [ "$VERSION_FROM_TAG" = "1" ]; then
    echo "版本 ${VERSION}（来自 tag ${TAG}），构建 ${BUILD}（git 提交数）"
else
    echo "版本 ${VERSION}（模板回退），构建 ${BUILD}（git 提交数）"
fi
