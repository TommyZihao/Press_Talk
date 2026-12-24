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
icons="${stage:h}/AppIcon.iconset"
mkdir "$icons"
for n in 16 32 128 256 512; do
    sips -z "$n" "$n" Assets/AppIcon.png --out "$icons/icon_${n}x${n}.png" >/dev/null
    sips -z "$((2*n))" "$((2*n))" Assets/AppIcon.png --out "$icons/icon_${n}x${n}@2x.png" >/dev/null
done
iconutil -c icns -o "$stage/Contents/Resources/AppIcon.icns" "$icons"
rm "$icons"/icon_*.png
rmdir "$icons"
swiftc -target arm64-apple-macosx27.0 -swift-version 5 -O -whole-module-optimization -module-name HoldTalk \
    Keys.swift Input.swift CodexFocus.swift WeChat.swift Clipboard.swift SpeechEngine.swift Corrections.swift MenuIcon.swift main.swift \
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
