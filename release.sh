#!/bin/bash
# release.sh — 打一个可以挂到 GitHub Release 上的 zip。
#
# 刻意不做公证：用 Apple 开发者 ID 签这个工具，等于把一个真实开发者身份绑到
# 「修改别家客户端」上。所以产物是 adhoc 签名的，README 里写清楚怎么过 Gatekeeper。
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$DIR"

# 从构建产物直接打包，不经过 /Applications：发版不应替换这台机器上正在用的那一份。
# build.sh 的 INSTALL_APP=0 路径已完成内嵌引擎、规范化与 adhoc 重签，产物与安装件逐字节同源。
BUILT_APP="$DIR/build/release-current/WeChatUnrevoke.app"
INSTALL_APP=0 CONFIG=Release UNIVERSAL=1 UNREVOKE_OUTPUT_APP="$BUILT_APP" ./build.sh
NAME="$(plutil -extract CFBundleName raw "$DIR/Info.plist")"
_XCODE_ENV_SH="${XCODE_ENV_SH:-$HOME/Dev/tools/dev/lib/tools/macapp/xcode_env.sh}"
if [ -f "$_XCODE_ENV_SH" ]; then
  # shellcheck source=/dev/null
  source "$_XCODE_ENV_SH"
  xcode_env_use macosx
fi
[ -d "$BUILT_APP" ] || { echo "❌ 找不到构建产物 $BUILT_APP"; exit 1; }
# 发行包里的 bundle 名与安装名一致（cask 的 app 条目按这个名字找）。
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/$NAME.app"
cp -R "$BUILT_APP" "$APP"

VERSION="$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")"
BUILD="$(plutil -extract CFBundleVersion raw "$APP/Contents/Info.plist")"
[ "$VERSION" = "$(plutil -extract CFBundleShortVersionString raw "$DIR/Info.plist")" ] \
  && [ "$BUILD" = "$(git rev-list --count HEAD)" ] \
  || { echo "❌ 构建产物版本与当前源码不一致，拒绝打包"; exit 1; }
OUT="${UNREVOKE_RELEASE_DIR:-$DIR/dist}"
mkdir -p "$OUT"
# 文件名只带版本号，不带 build ——
# Homebrew cask 的 url 是 "…/Unrevoke-#{version}.zip" 模板，多一段 build 号就套不上。
ZIP="$OUT/$NAME-$VERSION.zip"
rm -f "$ZIP"
# 不带扩展属性打包：包里的 20 项就是全部内容（含中英字符串与显示名资源），签名不依赖任何扩展属性。构建进程给文件打上的
# 系统标记（如 com.apple.provenance）否则会被存成 __MACOSX/._* 旁文件，随构建环境而变，被下面的清单门拒绝。
ditto -c -k --norsrc --noextattr --keepParent "$APP" "$ZIP"

# 自检：解出来的那份必须仍带得动引擎。压坏的包和没打包一样糟，且更难发现。
TMP="$(mktemp -d)"
ditto -x -k "$ZIP" "$TMP"
# The distributable has an exact manifest, including directory entries.
python3 - "$ZIP" <<'PY_MANIFEST'
import sys
import zipfile

allowed = {
    "WeChatUnrevoke.app/",
    "WeChatUnrevoke.app/Contents/",
    "WeChatUnrevoke.app/Contents/_CodeSignature/",
    "WeChatUnrevoke.app/Contents/_CodeSignature/CodeResources",
    "WeChatUnrevoke.app/Contents/MacOS/",
    "WeChatUnrevoke.app/Contents/MacOS/Unrevoke",
    "WeChatUnrevoke.app/Contents/Resources/",
    "WeChatUnrevoke.app/Contents/Resources/config.json",
    "WeChatUnrevoke.app/Contents/Resources/wechattweak",
    "WeChatUnrevoke.app/Contents/Resources/bin/",
    "WeChatUnrevoke.app/Contents/Resources/bin/unrevoke",
    "WeChatUnrevoke.app/Contents/Resources/AppIcon.icns",
    "WeChatUnrevoke.app/Contents/Resources/en.lproj/",
    "WeChatUnrevoke.app/Contents/Resources/en.lproj/InfoPlist.strings",
    "WeChatUnrevoke.app/Contents/Resources/en.lproj/Localizable.strings",
    "WeChatUnrevoke.app/Contents/Resources/zh-Hans.lproj/",
    "WeChatUnrevoke.app/Contents/Resources/zh-Hans.lproj/InfoPlist.strings",
    "WeChatUnrevoke.app/Contents/Resources/zh-Hans.lproj/Localizable.strings",
    "WeChatUnrevoke.app/Contents/Info.plist",
    "WeChatUnrevoke.app/Contents/PkgInfo",
}
with zipfile.ZipFile(sys.argv[1]) as archive:
    names = archive.namelist()
if len(names) != len(allowed) or set(names) != allowed:
    raise SystemExit("Archive manifest differs from the approved file list")
PY_MANIFEST
codesign --verify --deep --strict "$TMP/$NAME.app"
"$TMP/$NAME.app/Contents/Resources/wechattweak" versions \
  -c "$TMP/$NAME.app/Contents/Resources/config.json" >/dev/null \
  || { echo "❌ 打出来的包里引擎跑不起来"; rm -rf "$TMP"; exit 1; }
# 双架构门放在**解压出来的那份**上：要验的是别人下载到的东西，不是我这台机器上的构建产物。
for BIN in "$TMP/$NAME.app/Contents/MacOS/Unrevoke" "$TMP/$NAME.app/Contents/Resources/wechattweak" \
           "$TMP/$NAME.app/Contents/Resources/bin/unrevoke"; do
  A="$(lipo -archs "$BIN")"
  case "$A" in
    *arm64*x86_64*|*x86_64*arm64*) ;;
    *) echo "❌ $(basename "$BIN") 不是 universal（${A}）—— Intel Mac 上打不开，拒绝发布"; rm -rf "$TMP"; exit 1 ;;
  esac
done
# 真实启动门：单测、离屏自检和上面的引擎冒烟都到不了「用户双击之后」那条路径，1.0.11 的两处启动即崩
# 就是在它们全绿的情况下发出去的。对解压出来的这一份按架构各启动一次，过几秒仍在运行才放行。
# 启动的是静默副本（不进 Dock、窗口不上屏、不碰任何真实微信），详见脚本头注释。
python3 "$DIR/scripts/launch-check.py" "$TMP/$NAME.app" \
  || { echo "❌ 打出来的包启动后没能存活 —— 用户一打开就会崩，拒绝发布"; rm -rf "$TMP"; exit 1; }
rm -rf "$TMP"

echo "✅ $ZIP  ($(du -h "$ZIP" | cut -f1))"
echo "   上传：gh release create v$VERSION \"$ZIP\" --title \"v$VERSION\" --notes-file <(...)"
