#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")"
targetDir="$HOME/Applications"
if (( $# > 1 )) || [[ $# == 1 && "$1" != "--build-only" ]]; then
    echo "用法：/bin/zsh build.sh [--build-only]" >&2
    exit 2
fi
if [[ "${1:-}" == "--build-only" ]]; then
    targetDir="$PWD/.build"
fi
mkdir -p "$targetDir"
target="$targetDir/按住说话.app"
if [[ -e "$target" || -L "$target" ]]; then
    echo "应用已经存在，请先退出并移走原有的按住说话.app。"
    exit 1
fi
stage="$(mktemp -d "$targetDir/.holdtalk.XXXXXXXX")/按住说话.app"
mkdir -p "$stage/Contents/MacOS" "$stage/Contents/Resources"
plutil -lint Info.plist
cp Info.plist "$stage/Contents/"
cp README.md LICENSE "$stage/Contents/Resources/"
swiftc -swift-version 5 -O -whole-module-optimization -module-name HoldTalk \
    Keys.swift Input.swift WeChat.swift SpeechEngine.swift Corrections.swift main.swift \
    -o "$stage/Contents/MacOS/HoldTalk"
codesign --sign - --identifier local.tommy.HoldTalk "$stage"
codesign --verify --strict "$stage"
if [[ -e "$target" || -L "$target" ]]; then
    echo "目标已存在，构建结果位于 $stage" >&2
    exit 1
fi
mv "$stage" "$target"
rmdir "$(dirname "$stage")"
echo "$target"
