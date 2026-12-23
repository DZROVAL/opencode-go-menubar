#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
USER_HOME="${HOME}"
APP_SRC="$SCRIPT_DIR/OpenCodeGoMenuBar.app"
APP_DEST="$USER_HOME/Applications/OpenCodeGoMenuBar.app"
SUPPORT_DIR="$USER_HOME/Library/Application Support/OpenCodeGoMenuBar"
PLIST_DIR="$USER_HOME/Library/LaunchAgents"
PLIST_PATH="$PLIST_DIR/local.opencode-go-menubar.plist"
LABEL="local.opencode-go.menubar"
UID_NUM="$(id -u)"

fail() {
  echo "错误：$*" >&2
  exit 1
}

[ "$(uname -s)" = "Darwin" ] || fail "这个应用只支持 macOS。"
[ -d "$APP_SRC" ] || fail "安装包不完整：缺少 OpenCodeGoMenuBar.app。"
[ -f "$SCRIPT_DIR/status.mjs" ] || fail "安装包不完整：缺少 status.mjs。"

NODE_BIN="${OPENCODE_GO_NODE:-}"
if [ -z "$NODE_BIN" ]; then
  NODE_BIN="$(command -v node 2>/dev/null || true)"
fi
if [ -z "$NODE_BIN" ]; then
  for candidate in /opt/homebrew/bin/node /usr/local/bin/node; do
    if [ -x "$candidate" ]; then
      NODE_BIN="$candidate"
      break
    fi
  done
fi
[ -n "$NODE_BIN" ] || fail "未找到 Node.js。请先安装 Node.js 22 或更新版本（例如：brew install node），然后重新运行。"
NODE_BIN="$(cd "$(dirname "$NODE_BIN")" && pwd)/$(basename "$NODE_BIN")"
NODE_MAJOR="$("$NODE_BIN" -p 'process.versions.node.split(".")[0]')"
if [ "$NODE_MAJOR" -lt 22 ]; then
  fail "当前 Node.js 为 $("$NODE_BIN" -v)，需要 22 或更新版本。"
fi

MACHINE_ARCH="$(uname -m)"
APP_ARCHS="$(lipo -archs "$APP_SRC/Contents/MacOS/OpenCodeGoMenuBar" 2>/dev/null || true)"
if ! printf '%s\n' "$APP_ARCHS" | grep -qw "$MACHINE_ARCH"; then
  fail "应用不包含当前 Mac 架构（$MACHINE_ARCH）；安装包架构为：$APP_ARCHS。"
fi

CONSOLE_DATA_DIR="${OPENCODE_CONSOLE_DATA_DIR:-${XDG_DATA_HOME:-$USER_HOME/.local/share}/opencode-console}"
if [ ! -f "$CONSOLE_DATA_DIR/credential.json" ]; then
  cat >&2 <<'EOF'
还没有检测到这台 Mac 上的 OpenCode Console 登录。

请先在终端执行：
  npx @opencode/console login

如果这台 Mac 也需要用 Codex 接入 OpenCode Go，请执行：
  npx @opencode/console setup codex

完成登录后，再重新运行本安装脚本。
EOF
  exit 1
fi

mkdir -p "$USER_HOME/Applications" "$SUPPORT_DIR" "$PLIST_DIR"

launchctl bootout "gui/$UID_NUM/$LABEL" 2>/dev/null || true
pkill -x OpenCodeGoMenuBar 2>/dev/null || true
sleep 0.5

rm -rf "$APP_DEST"
ditto "$APP_SRC" "$APP_DEST"
xattr -dr com.apple.quarantine "$APP_DEST" 2>/dev/null || true
if command -v codesign >/dev/null 2>&1; then
  codesign --force --deep --sign - "$APP_DEST" >/dev/null 2>&1 || true
fi

install -m 755 "$SCRIPT_DIR/status.mjs" "$SUPPORT_DIR/status.mjs"

xml_escape() {
  printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'
}

APP_EXEC_XML="$(xml_escape "$APP_DEST/Contents/MacOS/OpenCodeGoMenuBar")"
NODE_XML="$(xml_escape "$NODE_BIN")"
TEMP_PLIST="$(mktemp "${TMPDIR:-/tmp}/opencode-go-menubar.XXXXXX")"

cat > "$TEMP_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>local.opencode-go.menubar</string>
  <key>ProgramArguments</key>
  <array>
    <string>${APP_EXEC_XML}</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>OPENCODE_GO_NODE</key>
    <string>${NODE_XML}</string>
  </dict>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <dict>
    <key>SuccessfulExit</key>
    <false/>
  </dict>
  <key>ThrottleInterval</key>
  <integer>10</integer>
  <key>LimitLoadToSessionType</key>
  <string>Aqua</string>
  <key>ProcessType</key>
  <string>Interactive</string>
  <key>StandardErrorPath</key>
  <string>/tmp/opencode-go-menubar.err.log</string>
</dict>
</plist>
EOF

chmod 600 "$TEMP_PLIST"
mv "$TEMP_PLIST" "$PLIST_PATH"

CHECK_FILE="$(mktemp "${TMPDIR:-/tmp}/opencode-go-menubar-check.XXXXXX")"
if "$NODE_BIN" "$SUPPORT_DIR/status.mjs" > "$CHECK_FILE" 2>/dev/null \
  && "$NODE_BIN" -e 'const fs=require("fs");const d=JSON.parse(fs.readFileSync(process.argv[1],"utf8"));process.exit(d.go&&d.go.ok?0:1)' "$CHECK_FILE"; then
  echo "OpenCode Go 用量读取验证成功。"
else
  echo "警告：暂时无法读取 OpenCode Go 用量。应用仍会安装；请检查网络和 npx @opencode/console status 的登录状态。"
fi
rm -f "$CHECK_FILE"

launchctl bootstrap "gui/$UID_NUM" "$PLIST_PATH"
sleep 2
if launchctl print "gui/$UID_NUM/$LABEL" >/dev/null 2>&1; then
  echo "安装完成：菜单栏会出现一个仪表盘图标，点击即可查看额度与今日 Tokens。"
else
  fail "应用启动失败。可在终端运行 launchctl print gui/$UID_NUM/$LABEL 检查原因。"
fi
