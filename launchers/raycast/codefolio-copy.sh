#!/bin/sh

# @raycast.schemaVersion 1
# @raycast.title 复制 Codefolio 片段
# @raycast.mode compact
# @raycast.packageName Codefolio
# @raycast.icon 📋
# @raycast.argument1 {"type":"text","placeholder":"子片段 ID"}

for app in /Applications/Codefolio.app "$HOME/Applications/Codefolio.app"; do
  cli="$app/Contents/Helpers/codefolio"
  if [ -x "$cli" ]; then
    "$cli" copy "$1" && printf '%s\n' '已复制'
    exit $?
  fi
done
printf '%s\n' '请将 Codefolio 安装到「应用程序」。' >&2
exit 1
