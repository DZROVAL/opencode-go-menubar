#!/bin/bash
set -euo pipefail

USER_HOME="${HOME}"
APP_DEST="$USER_HOME/Applications/OpenCodeGoMenuBar.app"
SUPPORT_DIR="$USER_HOME/Library/Application Support/OpenCodeGoMenuBar"
PLIST_PATH="$USER_HOME/Library/LaunchAgents/local.opencode-go-menubar.plist"
LABEL="local.opencode-go.menubar"
UID_NUM="$(id -u)"

launchctl bootout "gui/$UID_NUM/$LABEL" 2>/dev/null || true
pkill -x OpenCodeGoMenuBar 2>/dev/null || true
sleep 0.5

if [ -n "$APP_DEST" ] && [ "$APP_DEST" != "/" ]; then
  rm -rf "$APP_DEST"
fi
if [ -n "$SUPPORT_DIR" ] && [ "$SUPPORT_DIR" != "/" ]; then
  rm -rf "$SUPPORT_DIR"
fi
rm -f "$PLIST_PATH"

echo "已卸载 OpenCode Go 菜单栏应用和启动项。"
