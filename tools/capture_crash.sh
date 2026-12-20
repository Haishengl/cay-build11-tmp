#!/bin/bash
# Cay 真机取证脚本：不等 Xcode，直接用 pymobiledevice3 抓 iOS 27 真机的崩溃报告与系统日志
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/build/crash-capture"
mkdir -p "$OUT"
TS=$(date +%Y%m%d-%H%M%S)

echo "=== 1) 检查设备可见性 ==="
python3 - <<'PY'
import asyncio
from pymobiledevice3.usbmux import list_devices
async def main():
    devs = await list_devices()
    if not devs:
        print("未检测到 USB 设备。请插线 + 解锁 + 信任此电脑。")
    for d in devs:
        print("设备:", d)
asyncio.run(main())
PY

echo
echo "=== 2) 拉取系统 crash 报告 ==="
pymobiledevice3 crash pull "$OUT/crash-$TS" 2>&1 | tail -5

echo
echo "=== 3) 解析最新崩溃报告 ==="
pymobiledevice3 crash parse-latest 2>&1 | tail -80

echo
echo "=== 4) 导出目录: $OUT ==="
ls -la "$OUT" 2>/dev/null
