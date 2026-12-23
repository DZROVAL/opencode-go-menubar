#!/bin/bash
cd "$(dirname "$0")"
bash ./install.sh
STATUS=$?
echo
if [ "$STATUS" -eq 0 ]; then
  echo "安装成功。"
else
  echo "安装未完成，请查看上面的提示。"
fi
read -r -p "按回车键关闭窗口…" _
exit "$STATUS"
