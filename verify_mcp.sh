#!/bin/bash
# MCP 服务端接口验证：资源列表、资源读取、SSE、鉴权、Origin 防护
# 用法: ./verify_mcp.sh <host> <port> <token>
set -u
HOST="${1:-127.0.0.1}"
PORT="${2:-8787}"
TOKEN="${3:?需要令牌}"
BASE="http://$HOST:$PORT"
PASS=0; FAIL=0
ok(){ echo "  PASS  $1"; PASS=$((PASS+1)); }
bad(){ echo "  FAIL  $1"; FAIL=$((FAIL+1)); }

echo "=== 健康检查（无需令牌）==="
R=$(curl -s -m 5 "$BASE/health")
echo "$R" | grep -q '"ok":true' && ok "GET /health → $R" || bad "GET /health → $R"

echo "=== 鉴权：无令牌应 401 ==="
C=$(curl -s -m 5 -o /dev/null -w '%{http_code}' -X POST "$BASE/mcp" \
  -H 'Content-Type: application/json' -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}')
[ "$C" = "401" ] && ok "无令牌 → 401" || bad "无令牌 → $C（应为 401）"

echo "=== 鉴权：错误令牌应 401 ==="
C=$(curl -s -m 5 -o /dev/null -w '%{http_code}' -X POST "$BASE/mcp" \
  -H 'Content-Type: application/json' -H 'Authorization: Bearer wrongtoken' \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}')
[ "$C" = "401" ] && ok "错误令牌 → 401" || bad "错误令牌 → $C"

echo "=== Origin 头防护：带 Origin 应 403 ==="
C=$(curl -s -m 5 -o /dev/null -w '%{http_code}' -X POST "$BASE/mcp" \
  -H 'Content-Type: application/json' -H 'Origin: http://evil.example' \
  -H "Authorization: Bearer $TOKEN" -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}')
[ "$C" = "403" ] && ok "带 Origin → 403" || bad "带 Origin → $C（应为 403）"

echo "=== tools/list ==="
R=$(curl -s -m 5 -X POST "$BASE/mcp" -H 'Content-Type: application/json' \
  -H "Authorization: Bearer $TOKEN" -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}')
N=$(echo "$R" | grep -o 'cay_[a-z_]*' | sort -u | wc -l | tr -d ' ')
[ "$N" -ge 7 ] && ok "tools/list 返回 $N 个工具" || bad "tools/list 只有 $N 个工具：$R"

echo "=== initialize 应声明 resources 能力 ==="
R=$(curl -s -m 5 -X POST "$BASE/mcp" -H 'Content-Type: application/json' \
  -H "Authorization: Bearer $TOKEN" -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}')
echo "$R" | grep -q '"resources"' && ok "capabilities 含 resources" || bad "capabilities 缺 resources：$R"

echo "=== resources/list ==="
R=$(curl -s -m 5 -X POST "$BASE/mcp" -H 'Content-Type: application/json' \
  -H "Authorization: Bearer $TOKEN" -d '{"jsonrpc":"2.0","id":1,"method":"resources/list"}')
N=$(printf '%s' "$R" | python3 -c 'import sys,json
try:
    d=json.load(sys.stdin); print(len(d.get("result",{}).get("resources",[])))
except Exception:
    print(0)')
[ "$N" -ge 6 ] && ok "resources/list 返回 $N 份文档" || bad "resources/list 只有 $N 份：$R"

echo "=== resources/read ==="
R=$(curl -s -m 5 -X POST "$BASE/mcp" -H 'Content-Type: application/json' \
  -H "Authorization: Bearer $TOKEN" \
  -d '{"jsonrpc":"2.0","id":1,"method":"resources/read","params":{"uri":"cay://guide/overview"}}')
echo "$R" | grep -q 'MCP 服务总览' && ok "resources/read 返回文档正文" || bad "resources/read 内容异常：${R:0:120}"

echo "=== resources/read 未知 uri 应报错 ==="
R=$(curl -s -m 5 -X POST "$BASE/mcp" -H 'Content-Type: application/json' \
  -H "Authorization: Bearer $TOKEN" \
  -d '{"jsonrpc":"2.0","id":1,"method":"resources/read","params":{"uri":"cay://guide/nope"}}')
echo "$R" | grep -q '没有这份文档' && ok "未知 uri 正确报错" || bad "未知 uri 未报错：$R"

echo "=== SSE：Accept: text/event-stream ==="
R=$(curl -s -m 5 -X POST "$BASE/mcp" -H 'Content-Type: application/json' \
  -H 'Accept: application/json, text/event-stream' -H "Authorization: Bearer $TOKEN" \
  -d '{"jsonrpc":"2.0","id":1,"method":"ping"}')
echo "$R" | grep -q 'event: message' && ok "SSE 返回 event: message 帧" || bad "SSE 帧格式异常：${R:0:160}"
echo "$R" | grep -q 'data: ' && ok "SSE 含 data 字段" || bad "SSE 缺 data 字段"

echo "=== GET /mcp 建流（应 200 且 text/event-stream）==="
C=$(curl -s -m 5 -o /dev/null -w '%{http_code}' -X GET "$BASE/mcp" \
  -H 'Accept: text/event-stream' -H "Authorization: Bearer $TOKEN")
[ "$C" = "200" ] && ok "GET /mcp → 200" || bad "GET /mcp → $C"

echo "=== DELETE /mcp 断会话 ==="
C=$(curl -s -m 5 -o /dev/null -w '%{http_code}' -X DELETE "$BASE/mcp" -H "Authorization: Bearer $TOKEN")
[ "$C" = "200" ] && ok "DELETE /mcp → 200" || bad "DELETE /mcp → $C"

echo
echo "通过 $PASS 项，失败 $FAIL 项"
[ "$FAIL" = "0" ] || exit 1
