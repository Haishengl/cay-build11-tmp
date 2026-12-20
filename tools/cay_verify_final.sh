#!/bin/bash
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUNDLE=io.github.qimooo.cay
OUT="$ROOT/build/shots/final"
mkdir -p "$OUT"
LOG="$ROOT/build/verify-final.log"
: > "$LOG"

run_scene() {
  local kind="$1" val="$2" name="$3"
  xcrun simctl terminate booted "$BUNDLE" >/dev/null 2>&1
  sleep 1
  case "$kind" in
    page)
      SIMCTL_CHILD_CAY_E2E_TAB=3 SIMCTL_CHILD_CAY_E2E_SKIP_CONSENT=1 SIMCTL_CHILD_CAY_E2E_SETTINGS_PAGE="$val" xcrun simctl launch booted "$BUNDLE" >/dev/null 2>&1 ;;
    group)
      SIMCTL_CHILD_CAY_E2E_TAB=3 SIMCTL_CHILD_CAY_E2E_SKIP_CONSENT=1 SIMCTL_CHILD_CAY_E2E_SCENE="group:$val" xcrun simctl launch booted "$BUNDLE" >/dev/null 2>&1 ;;
    scene)
      SIMCTL_CHILD_CAY_E2E_TAB=3 SIMCTL_CHILD_CAY_E2E_SKIP_CONSENT=1 SIMCTL_CHILD_CAY_E2E_SCENE="$val" xcrun simctl launch booted "$BUNDLE" >/dev/null 2>&1 ;;
    mine)
      xcrun simctl launch booted "$BUNDLE" >/dev/null 2>&1 ;;
  esac
  sleep 5
  local pid
  pid="$(xcrun simctl spawn booted launchctl list 2>/dev/null | grep "$BUNDLE" | awk '{print $1}')"
  local state="DEAD"
  if [ -n "$pid" ] && [ "$pid" != "-" ]; then state="ALIVE"; fi
  xcrun simctl io booted screenshot "$OUT/$name.png" >/dev/null 2>&1
  echo "$state $name pid=$pid" | tee -a "$LOG"
  [ "$state" = "ALIVE" ] && echo "alive" || echo "dead"
}

echo "=== 本次改动新增/相关页 ===" > "$LOG"
run_scene page readerSettings 01_readerSettings_theme
run_scene scene highlightStyle 02_highlightStyleList
run_scene page cayHighlight 03_cayHighlightRules
run_scene group look 04_look_removed
run_scene mine 05_mine_root

echo "=== 旧页面回归 ===" >> "$LOG"
for p in chapterRules replaceRules readAloudManage advanced fonts themeGallery backupRestore mcp stats readingAdvanced sources; do
  run_scene page "$p" "old_$p"
done

echo "=== 汇总 ===" >> "$LOG"
grep -c '^ALIVE' "$LOG" | xargs echo "ALIVE=" | tee -a "$LOG"
grep -c '^DEAD' "$LOG" | xargs echo "DEAD=" | tee -a "$LOG"
