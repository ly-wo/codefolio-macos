#!/bin/sh

# @raycast.schemaVersion 1
# @raycast.title 搜索 Codefolio 片段
# @raycast.mode fullOutput
# @raycast.packageName Codefolio
# @raycast.icon 🗂
# @raycast.argument1 {"type":"text","placeholder":"标题、标签或代码","optional":true}

for app in /Applications/Codefolio.app "$HOME/Applications/Codefolio.app"; do
  cli="$app/Contents/Helpers/codefolio"
  if [ -x "$cli" ]; then exec "$cli" search --text "$@"; fi
done
printf '%s\n' '请将 Codefolio 安装到「应用程序」。' >&2
exit 1
