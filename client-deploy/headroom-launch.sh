#!/usr/bin/env bash
# headroom-launch.sh — 用「本项目 fork 编译的 headroom」启动代理。
#
# 可移植：自动探测项目根（本脚本位于 <repo>/client-deploy/，项目根 = 上一级）。
#   也可用环境变量 HEADROOM_DEV_DIR 覆盖项目根路径。
# 只读 ~/.claude/settings.json（拿上游地址 + token），不修改 settings.json。
# 由 launchd 调用，也可手动执行。修改上游地址只需编辑 settings.json 后重启代理。
#
# 环境变量:
#   HEADROOM_DEV_DIR     项目根路径（默认: 自动探测本脚本上级目录）
#   HEADROOM_SETTINGS    settings.json 路径（默认: ~/.claude/settings.json）
#   HEADROOM_PORT        代理监听端口（默认: 8787）

set -euo pipefail

# 项目根 = 本脚本所在目录的上一级
PROJECT_DIR="${HEADROOM_DEV_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
HEADROOM_BIN="$PROJECT_DIR/.venv/bin/headroom"
if [ ! -x "$HEADROOM_BIN" ]; then
  echo "✗ 项目 headroom 不可执行: $HEADROOM_BIN" >&2
  echo "  先在 $PROJECT_DIR 跑: uv sync --extra dev --extra proxy --extra code --extra relevance" >&2
  echo "  （并装好 Rust 工具链 1.95.0，见 client-deploy/README.md）" >&2
  exit 1
fi

SETTINGS="${HEADROOM_SETTINGS:-$HOME/.claude/settings.json}"
if [ ! -r "$SETTINGS" ]; then
  echo "✗ settings 不可读: $SETTINGS" >&2
  echo "  请确认 ~/.claude/settings.json 的 env 里有 ANTHROPIC_BASE_URL 和 ANTHROPIC_API_KEY/ANTHROPIC_AUTH_TOKEN" >&2
  exit 1
fi

command -v jq >/dev/null 2>&1 || { echo "✗ 需要 jq（macOS: brew install jq）" >&2; exit 1; }

# 从 settings.json 提取（兼容 ANTHROPIC_AUTH_TOKEN 和 ANTHROPIC_API_KEY 两种键名）
ANTHROPIC_BASE_URL="$(jq -er '.env.ANTHROPIC_BASE_URL' "$SETTINGS")"
ANTHROPIC_API_KEY="$(jq -er '.env.ANTHROPIC_API_KEY // .env.ANTHROPIC_AUTH_TOKEN' "$SETTINGS")"

# headroom 读取 ANTHROPIC_TARGET_API_URL 作为上游地址
export ANTHROPIC_TARGET_API_URL="$ANTHROPIC_BASE_URL"
export ANTHROPIC_API_KEY="$ANTHROPIC_API_KEY"

# ── 诊断结论：0.28.0 已不复现 0.27.0 的卡死 ────────────────────────────────
# 0.27.0 卡死根因是 quota tracker 无超时访问 chatgpt.com，国内 DNS 污染致
# TCP SYN_SENT 永久挂起、阻塞 asyncio 事件循环；0.28.0 已加超时/可用性门控。
export HEADROOM_UPDATE_CHECK=off   # 保留：避免后台连 PyPI（国内无意义）
# 若某天又卡死，取消下面两行注释，二分定位是 Kompress 还是 CCR：
# export HEADROOM_DISABLE_KOMPRESS=1
# export HEADROOM_NO_CCR_PROACTIVE_EXPANSION=1

# 上游若在国内（如 DashScope），代理进程本身不要走翻墙代理
unset HTTP_PROXY HTTPS_PROXY ALL_PROXY || true

# 不打印 key，只记录上游 host + 版本
printf '  upstream = %s\n' "$ANTHROPIC_BASE_URL" >&2
printf '  headroom = %s (%s)\n' "$HEADROOM_BIN" "$("$HEADROOM_BIN" --version 2>/dev/null || echo '?')" >&2

exec "$HEADROOM_BIN" proxy \
  --host 127.0.0.1 --port "${HEADROOM_PORT:-8787}" \
  --mode token --no-cache --no-telemetry \
  --anthropic-api-url "$ANTHROPIC_BASE_URL"
