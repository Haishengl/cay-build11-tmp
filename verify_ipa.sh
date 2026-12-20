#!/bin/bash
# Cay 真机 IPA 静态自检（不需要连真机）
# 逐项检查真机闪退的已知根因，全部 PASS 才算可装机。
# 用法: ./verify_ipa.sh [ipa路径]
set -u
ROOT="$(cd "$(dirname "$0")" && pwd)"
IPA="${1:-}"
if [ -z "$IPA" ]; then
  IPA=$(ls -t "$ROOT"/ipa/Cay-*.ipa 2>/dev/null | grep -v '\.prev$' | head -1)
fi
T=$(mktemp -d)
FAIL=0
ok(){ echo "  PASS  $1"; }
bad(){ echo "  FAIL  $1"; FAIL=1; }

echo "检查 $IPA"
[ -f "$IPA" ] || { echo "IPA 不存在"; exit 1; }
unzip -q -o "$IPA" -d "$T" || { echo "解压失败"; exit 1; }
APP="$T/Payload/Cay.app"

echo "[1] 架构"
A=$(lipo -info "$APP/Cay" 2>/dev/null | sed 's/.*: //')
[ "$A" = "arm64" ] && ok "主程序 $A" || bad "主程序架构 $A（应 arm64）"

echo "[2] @rpath 可解析（真机 dyld 加载路径）"
otool -l "$APP/Cay" | awk '/cmd LC_RPATH/{f=1} f&&/path /{print $2; f=0}' > "$T/rp.txt"
FOUNDALL=1
for d in $(otool -L "$APP/Cay" | awk '/@rpath\//{print $1}'); do
  HIT=""
  DN="${d#@rpath/}"
  while read -r rp; do
    case "$rp" in
      @executable_path*) cand="$APP/${rp#@executable_path}" ;;
      *) cand="$APP/$rp" ;;
    esac
    [ -f "$cand/$DN" ] && { HIT="$cand/$DN"; break; }
  done < "$T/rp.txt"
  if [ -n "$HIT" ]; then ok "$d"; else bad "$d 解析失败（rpath: $(tr '\n' ' ' < "$T/rp.txt")）"; FOUNDALL=0; fi
done
echo "     rpath 列表: $(tr '\n' ' ' < "$T/rp.txt")"

echo "[3] 嵌套代码签名（codesign --deep 校验不可信，必须逐层查）"
for FW in "$APP/Frameworks"/*.framework; do
  [ -e "$FW" ] || continue
  codesign -dv "$FW" 2>&1 | grep -q "not signed" && bad "$(basename "$FW") 未签名" || ok "$(basename "$FW") 已签名"
  FB="$FW/$(basename "$FW" .framework)"
  [ -f "$FB" ] && { codesign -dv "$FB" 2>&1 | grep -q "not signed" && bad "$(basename "$FB") 未签名" || ok "$(basename "$FB") 已签名"; }
done
codesign -dv "$APP" 2>&1 | grep -q "not signed" && bad "主程序未签名" || ok "主程序已签名"

echo "[4] Info.plist 平台键"
for k in CFBundleSupportedPlatforms UIDeviceFamily CFBundleExecutable CFBundleIdentifier MinimumOSVersion; do
  V=$(/usr/libexec/PlistBuddy -c "Print :$k" "$APP/Info.plist" 2>/dev/null)
  [ -n "$V" ] && ok "$k = $(echo "$V" | tr '\n' ' ')" || bad "$k 缺失"
done

echo "[5] iCloud 残留（ad-hoc 签名会导致真机拒绝安装）"
/usr/libexec/PlistBuddy -c "Print :NSUbiquitousContainers" "$APP/Info.plist" >/dev/null 2>&1 && bad "NSUbiquitousContainers 残留" || ok "无 NSUbiquitousContainers"

echo "[6] 引擎死重量（Cay 是纯原生引擎，不得携带 JVM 引擎）"
[ -d "$APP/Frameworks" ] && bad "包内存在 Frameworks/ 目录（应为空）" || ok "无 Frameworks/ 目录"
otool -L "$APP/Cay" | grep -qiE 'oldengine|jvm' && bad "主程序仍链接旧引擎框架" || ok "主程序无旧引擎动态依赖"
du -sk "$APP" | awk '{printf "     包体 %.1f MB\n", $1/1024}'

echo "[7] 版本"
echo "     $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Info.plist") build $(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Info.plist")"

rm -rf "$T"
echo
[ "$FAIL" = "0" ] && echo "全部通过，可装机测试。" || echo "存在失败项，装机必闪退。"
exit $FAIL
