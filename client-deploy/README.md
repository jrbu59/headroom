# client-deploy — Headroom 代理快速编译部署

把本项目（fork 源码，版本 0.28.0）编译成带 Rust 核心的 headroom 代理，并在本机以 launchd 自启常驻。Claude Code 通过 `cc-headroom` 走代理，享受 token 压缩。

两个脚本都是**可移植**的：自动探测项目根路径，不硬编码用户目录，拷到其他机器即可用。

| 脚本 | 作用 |
|------|------|
| `headroom-launch.sh` | 启动代理：只读 `~/.claude/settings.json` 拿上游地址+token → `exec` 项目 `.venv/bin/headroom proxy` |
| `cc-headroom` | 客户端：探代理 `readyz` → `ANTHROPIC_BASE_URL=代理` → `exec claude`，对 settings.json 零写入 |

## 链路

```
开机/崩溃重启
  └─ launchd (com.headroom.proxy)
       └─ client-deploy/headroom-launch.sh
            ├─ jq 读 ~/.claude/settings.json（只取上游 URL + token）
            └─ exec <repo>/.venv/bin/headroom proxy  (0.28.0, _core loaded)
                 └─ 监听 127.0.0.1:8787 → 转发上游（带压缩）

cc-headroom → 探 :8787/readyz → ANTHROPIC_BASE_URL=:8787 → exec claude
```

---

## 一、前置依赖

| 依赖 | 版本 | 安装 |
|------|------|------|
| Rust | 1.95.0（项目 `rust-toolchain.toml` 锁定） | 见下 |
| uv | 任意较新版本 | `curl -LsSf https://astral.sh/uv/install.sh \| sh` |
| jq | 任意 | macOS: `brew install jq` |
| Node | 18+（仅 commitlint hook 需要，可跳过） | — |
| Python | 3.10+（uv 会自动取） | — |

## 二、部署步骤

### 1. 拿到项目源码

```bash
git clone <你的 fork 地址> headroom
cd headroom
```

### 2. 装 Rust 工具链（编译 `_core` 扩展必需）

```bash
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y
source "$HOME/.cargo/env"
rustup toolchain install 1.95.0 -c rustfmt,clippy --profile minimal
rustc --version   # 应显示 1.95.0
```

> 若网络受限，先挂代理：`export HTTPS_PROXY=http://127.0.0.1:7890`（端口改你自己的）。

### 3. 创建 venv 并编译（含 Rust 扩展 `headroom._core`）

```bash
uv sync --extra dev --extra proxy --extra code --extra relevance
```

> 首次编译会下载并编译 tokio/axum/reqwest/pyo3 等，挂代理下约 5–15 分钟。
> 验证：`uv run python -c "import headroom._core; print('OK')"` 与 `uv run headroom --version`（应显示 0.28.0）。

### 4. 配置 `~/.claude/settings.json`

确保 `env` 里有上游地址和 token（脚本只读这两个键）：

```json
{
  "env": {
    "ANTHROPIC_BASE_URL": "https://dashscope.aliyuncs.com/apps/anthropic",
    "ANTHROPIC_AUTH_TOKEN": "sk-你的token"
  }
}
```

> 兼容 `ANTHROPIC_API_KEY`（脚本两个键都认）。上游可以是任何 Anthropic 兼容端点。

### 5. 预拉 ONNX 模型（可选，但推荐）

Kompress 文本压缩和 SmartCrusher relevance 评分依赖 HuggingFace 模型。**首次请求时会自动下载**，但预拉可避免首请求阻塞。挂代理后：

```bash
# Kompress 主模型（261MB）
uv run hf download chopratejas/kompress-v2-base onnx/kompress-int8-wo.onnx
# 配套 tokenizer
uv run hf download answerdotai/ModernBERT-base
# bge-small 嵌入模型（~30MB，SmartCrusher relevance 用）
uv run python -c "from fastembed import TextEmbedding; list(TextEmbedding('BAAI/bge-small-en-v1.5').embed(['warmup'])); print('bge OK')"
```

> - 代理是 **SOCKS** 时需补 `uv pip install socksio`（httpx 走 socks 用）。
> - 代理不灵可走镜像：`export HF_ENDPOINT=https://hf-mirror.com` 并 `unset HTTP_PROXY HTTPS_PROXY ALL_PROXY`。
> - 想跳过 Kompress（先不求压缩、只求转发通）：`export HEADROOM_DISABLE_KOMPRESS=1` 再启动代理。

---

## 三、启动代理

### 方式 A：前台（调试看日志）

```bash
bash client-deploy/headroom-launch.sh
```

### 方式 B：后台

```bash
nohup client-deploy/headroom-launch.sh > /tmp/headroom-proxy.log 2>&1 &
```

### 方式 C：launchd 开机自启（推荐，常驻）

```bash
# 自动适配你的 HOME 和项目路径，生成 plist
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.." && pwd)"
# 若手动执行上面一行取不到正确路径，改用绝对路径，例如：
# REPO_DIR="$HOME/headroom"

mkdir -p "$HOME/.headroom/logs"
cat > "$HOME/Library/LaunchAgents/com.headroom.proxy.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>com.headroom.proxy</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/bash</string>
    <string>$REPO_DIR/client-deploy/headroom-launch.sh</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ThrottleInterval</key><integer>10</integer>
  <key>StandardOutPath</key><string>$HOME/.headroom/logs/proxy.log</string>
  <key>StandardErrorPath</key><string>$HOME/.headroom/logs/proxy.log</string>
  <key>WorkingDirectory</key><string>$HOME/.headroom</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key><string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
    <key>HOME</key><string>$HOME</string>
  </dict>
</dict>
</plist>
EOF

launchctl load -w "$HOME/Library/LaunchAgents/com.headroom.proxy.plist"
```

验证：

```bash
curl -s http://127.0.0.1:8787/readyz    # {"status":"healthy",...,"version":"0.28.0","rust_core":"loaded"}
launchctl list com.headroom.proxy      # 看 PID / LastExitStatus
```

---

## 四、用 cc-headroom 走代理

```bash
chmod +x client-deploy/cc-headroom
client-deploy/cc-headroom              # 交互模式
client-deploy/cc-headroom -p "任务..."  # headless
```

> 建议把脚本软链到 PATH：`ln -sf "$PWD/client-deploy/cc-headroom" ~/.local/bin/cc-headroom`（确保 `~/.local/bin` 在 PATH）。

## 五、Web 管理界面

代理在跑时，浏览器打开：

```
http://127.0.0.1:8787/dashboard
```

其他端点（均只允许本机 loopback 访问）：`/stats`、`/stats-history`、`/metrics`、`/health`、`/admin/upstream`、`/admin/runtime-env`。

---

## 六、环境变量参考

| 变量 | 默认 | 说明 |
|------|------|------|
| `HEADROOM_DEV_DIR` | 自动探测（脚本上级目录） | 项目根路径 |
| `HEADROOM_SETTINGS` | `~/.claude/settings.json` | 配置文件路径 |
| `HEADROOM_PORT` | `8787` | 代理监听端口 |
| `HEADROOM_URL` | `http://127.0.0.1:8787` | cc-headroom 探测的代理地址 |
| `HEADROOM_UPDATE_CHECK` | `off`（脚本内设） | 关闭后台 PyPI 更新检查 |
| `HEADROOM_DISABLE_KOMPRESS` | 未设（启用） | 设 `1` 跳过 Kompress ONNX 加载 |
| `HEADROOM_NO_CCR_PROACTIVE_EXPANSION` | 未设（启用） | 设 `1` 跳过 CCR 主动展开 |

## 七、常用运维命令

```bash
launchctl list com.headroom.proxy                                    # 状态
curl -s http://127.0.0.1:8787/readyz                                 # 健康
launchctl unload ~/Library/LaunchAgents/com.headroom.proxy.plist     # 停（关自启）
launchctl load -w ~/Library/LaunchAgents/com.headroom.proxy.plist    # 启（恢复自启）
tail -f ~/.headroom/logs/proxy.log                                   # 日志
```

升级源码后重新编译：

```bash
cd <repo> && git pull && uv sync --extra dev --extra proxy --extra code --extra relevance
launchctl unload ~/Library/LaunchAgents/com.headroom.proxy.plist
launchctl load -w ~/Library/LaunchAgents/com.headroom.proxy.plist
```

## 八、故障诊断

**代理卡死/请求不返回**：0.28.0 已修复 0.27.0 的卡死（quota tracker 加了超时/可用性门控，`lsof` 实测无 `SYN_SENT`）。若仍卡，编辑 `headroom-launch.sh` 取消这两行注释，二分定位：

```bash
export HEADROOM_DISABLE_KOMPRESS=1
export HEADROOM_NO_CCR_PROACTIVE_EXPANSION=1
```

排查对外连接（看有无遗留 `SYN_SENT`）：

```bash
PID=$(pgrep -f "headroom.*proxy" | head -1)
lsof -nP -iTCP -a -p "$PID" | grep -iv 127.0.0.1
```

**编译失败 / crate 下不来**：确认 `HTTPS_PROXY` 已挂、`CARGO_NET_TIMEOUT=300`。

**HF 模型下不来**：装 `socksio`（SOCKS 代理时）或换 `HF_ENDPOINT=https://hf-mirror.com`。

**`headroom._core` 找不到**：先 `uv sync` 编译；改了 Rust 代码后重跑 `make verify-rust-core` 或 `bash scripts/build_rust_extension.sh`。
