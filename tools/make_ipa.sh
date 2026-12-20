#!/bin/bash
# 用 xcodebuild 产物打真机 IPA：ad-hoc 签名 + Payload 打包 + 全量自检
# 用法: ./tools/make_ipa.sh <xcodebuild 产出的 .app 路径> [输出名]
set -e

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_IN="$1"
NAME="${2:-Cay}"
if [ -z "$APP_IN" ]; then
  echo "用法: $0 <Cay.app 路径>"; exit 1
fi
if [ ! -d "$APP_IN" ]; then
  echo "产物不存在: $APP_IN"; exit 1
fi

STAGE="$ROOT/build/ipa-stage-xcode"
OUT_DIR="$ROOT/ipa"
DL_DIR="/Users/huangchun/Downloads"

echo "==> 输入产物: $APP_IN"
rm -rf "$STAGE"; mkdir -p "$STAGE/Payload"
ditto "$APP_IN" "$STAGE/Payload/Cay.app"

APP="$STAGE/Payload/Cay.app"

# Cay 3.0 已在源码层移除 iCloud 容器声明（备份只走 WebDAV），
# 这里再做一次兜底清理，确保 ad-hoc 签名包里不残留任何 iCloud 键。
/usr/libexec/PlistBuddy -c "Delete :NSUbiquitousContainers" "$APP/Info.plist" 2>/dev/null || true

echo "==> 架构检查"
lipo -info "$APP/Cay"

echo "==> @rpath 解析检查"
otool -L "$APP/Cay" | awk '/@rpath\//{print $1}' > "$ROOT/build/rpath_xcode.txt"
RC=0
for d in $(cat "$ROOT/build/rpath_xcode.txt"); do
  DN="${d#@rpath/}"
  FOUND=""
  while read -r rp; do
    case "$rp" in
      @executable_path*) cand="$APP/${rp#@executable_path}" ;;
      *) cand="$APP/$rp" ;;
    esac
    if [ -f "$cand/$DN" ]; then FOUND="$cand/$DN"; break; fi
  done < <(otool -l "$APP/Cay" | awk '/cmd LC_RPATH/{f=1} f&&/path /{print $2; f=0}')
  if [ -n "$FOUND" ]; then echo "    OK  $d -> $FOUND"; else echo "    ✗   $d 解析失败"; RC=1; fi
done
[ "$RC" = "0" ] || { echo "自检失败：@rpath 解析不了框架"; exit 1; }

echo "==> ad-hoc 签名（先签嵌套 framework，再签 App）"
for FW in "$APP/Frameworks"/*.framework; do
  [ -e "$FW" ] || continue
  codesign --force --sign - --timestamp=none "$FW" 2>&1 | tail -1 || true
done
codesign --force --sign - --timestamp=none --generate-entitlement-der "$APP" 2>&1 | tail -2 || true

echo "==> 签名自检"
codesign --verify --deep --strict "$APP" && echo "    OK  deep verify" || { echo "    ✗ 签名校验失败"; exit 1; }
for FW in "$APP/Frameworks"/*.framework; do
  [ -e "$FW" ] || continue
  if codesign -dv "$FW" 2>&1 | grep -q "not signed"; then echo "    ✗   $(basename "$FW") 未签名"; exit 1; else echo "    OK  $(basename "$FW") 已签名"; fi
  FBIN="$FW/$(basename "$FW" .framework)"
  if [ -f "$FBIN" ] && codesign -dv "$FBIN" 2>&1 | grep -q "not signed"; then echo "    ✗   $(basename "$FBIN") 未签名"; exit 1; fi
done
if codesign -dv "$APP" 2>&1 | grep -q "not signed"; then echo "    ✗   Cay.app 未签名"; exit 1; else echo "    OK  Cay.app 已签名"; fi

echo "==> 源码符号一致性（全量）"
python3 "$ROOT/build_verify.py" "$ROOT" "$APP/Cay" device || exit 1

VER=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Info.plist")
BUILD_N=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$APP/Info.plist")
OUT_IPA="$OUT_DIR/$NAME-$VER-$BUILD_N.ipa"
mkdir -p "$OUT_DIR"
rm -f "$OUT_IPA"
( cd "$STAGE" && zip -q -r -y "$OUT_IPA" Payload )

echo "==> 最终 IPA 回读校验"
rm -rf "$ROOT/build/ipa-verify-xcode"; mkdir -p "$ROOT/build/ipa-verify-xcode"
( cd "$ROOT/build/ipa-verify-xcode" && unzip -qo "$OUT_IPA" "Payload/Cay.app/Cay" )
A=$(shasum -a 256 "$APP/Cay" | awk '{print $1}')
B=$(shasum -a 256 "$ROOT/build/ipa-verify-xcode/Payload/Cay.app/Cay" | awk '{print $1}')
[ "$A" = "$B" ] || { echo "    ✗   IPA 内二进制与签名产物不一致"; exit 1; }
echo "    OK  IPA 内二进制一致"
python3 "$ROOT/build_verify.py" "$ROOT" "$ROOT/build/ipa-verify-xcode/Payload/Cay.app/Cay" device || exit 1

cp "$OUT_IPA" "$DL_DIR/" && echo "==> 已复制到 $DL_DIR/"
for TOP in "$STAGE"/*; do [ -e "$TOP" ] || continue; rm -rf "$TOP" 2>/dev/null || true; done
echo "==> IPA: $OUT_IPA"
ls -lh "$OUT_IPA"
shasum -a 256 "$OUT_IPA"
