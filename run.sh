#!/bin/bash
# 构建并启动 RestTick
set -euo pipefail
cd "$(dirname "$0")"

./scripts/build_app.sh "$@"

# App 有单实例保护：旧进程没退出时 open 只会激活旧进程，界面仍是旧包。
pkill -x RestTick 2>/dev/null || true
for _ in $(seq 1 50); do
    pgrep -x RestTick >/dev/null || break
    sleep 0.1
done
pkill -9 -x RestTick 2>/dev/null || true
sleep 0.2

open dist/RestTick.app

echo "RestTick 已启动，请在菜单栏查看计时。"
