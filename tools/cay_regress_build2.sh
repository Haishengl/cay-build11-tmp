#!/bin/bash
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUNDLE=io.github.qimooo.cay
OUT="$ROOT/build/shots/build2"
mkdir -p "$OUT"
LOG="$ROOT/build/regress-build2.log"
: > "$LOG"

scenes=(
  "mine:"
  "group:group:look"
  "group:group:read"
  "group:group:source"
  "group:group:data"
  "group:group:misc"
  "page:chapterRules"
  "page:replaceRules"
  "page:readAloudManage"
  "page:cacheManage"
  "page:advanced"
  "page:syncContent"
  "page:fonts"
  "page:themeGallery"
  "page:backupRestore"
  "page:mcp"
  "page:stats"
  "page:readingAdvanced"
  "page:cayHighlight"
  "page:sources"
)

alive_count=0
dead_count=0

for item in "${scenes[@]}"; do
  kind="${item%%:*}"
  val="${item#*:}"
  name="$(echo "$kind-$val" | tr ':/' '__')"

  xcrun simctl terminate booted "$BUNDLE" >/dev/null 2>&1
  sleep 1

  if [ "$kind" = "group" ]; then
    SIMCTL_CHILD_CAY_E2E_TAB=3 SIMCTL_CHILD_CAY_E2E_SCENE="$val" xcrun simctl launch booted "$BUNDLE" >/dev/null 2>&1
  elif [ "$kind" = "page" ]; then
    SIMCTL_CHILD_CAY_E2E_TAB=3 SIMCTL_CHILD_CAY_E2E_SETTINGS_PAGE="$val" xcrun simctl launch booted "$BUNDLE" >/dev/null 2>&1
  else
    SIMCTL_CHILD_CAY_E2E_TAB=3 xcrun simctl launch booted "$BUNDLE" >/dev/null 2>&1
  fi

  sleep 4
  pid="$(xcrun simctl spawn booted launchctl list 2>/dev/null | grep "$BUNDLE" | awk '{print $1}')"
  if [ -n "$pid" ] && [ "$pid" != "-" ]; then
    alive_count=$((alive_count+1))
    state="ALIVE"
  else
    dead_count=$((dead_count+1))
    state="DEAD"
  fi

  xcrun simctl io booted screenshot "$OUT/$name.png" >/dev/null 2>&1
  echo "$state $name pid=$pid" >> "$LOG"
  echo "$state $name pid=$pid"
done

echo "=== alive=$alive_count dead=$dead_count ===" >> "$LOG"
echo "=== alive=$alive_count dead=$dead_count ==="
