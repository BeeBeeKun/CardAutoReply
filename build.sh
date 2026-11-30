#!/bin/bash
# CardAutoReply 构建脚本
# 用法：
#   ./build.sh                 # 只编译
#   ./build.sh package         # 打 rootful .deb -> ./packages/
#   ./build.sh package rootless# 打 rootless .deb
#   ./build.sh clean

set -e
export THEOS="${THEOS:-$HOME/theos}"

if [ "$(uname)" = "Darwin" ] && [ -z "$DEVELOPER_DIR" ]; then
  if [ -d "/Library/Developer/CommandLineTools" ]; then
    export DEVELOPER_DIR="/Library/Developer/CommandLineTools"
  else
    export DEVELOPER_DIR="$(xcode-select -p 2>/dev/null || echo '/Applications/Xcode.app/Contents/Developer')"
  fi
fi

cd "$(dirname "$0")"

new_args=()
for arg in "$@"; do
  if [ "$arg" = "rootless" ]; then
    export THEOS_PACKAGE_SCHEME=rootless
  else
    new_args+=("$arg")
  fi
done

exec make "${new_args[@]}"
