#!/bin/bash
# SquirrelVoice 卸载脚本
# 用法：
#   bash uninstall.sh            卸载输入法（保留 ~/Library/Rime 用户词库和 ~/.squirrelvoice 配置）
#   bash uninstall.sh --purge    连同用户数据一起删除（词库/自造词/声纹/API key，不可恢复！）
set -e

echo "==> 停止 Squirrel"
killall Squirrel 2>/dev/null || true

echo "==> 移除输入法本体（需要管理员权限）"
for app in "/Library/Input Methods/Squirrel.app" "/Applications/Squirrel.app"; do
  if [ -d "$app" ]; then
    sudo rm -rf "$app" && echo "    已删除 $app"
  else
    echo "    不存在，跳过：$app"
  fi
done

lsregister="/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister"
"$lsregister" -u "/Library/Input Methods/Squirrel.app" 2>/dev/null || true

if [ "$1" = "--purge" ]; then
  echo "==> 删除用户数据"
  echo "    - ~/Library/Rime      （用户词库、自造词、自定义配置）"
  echo "    - ~/.squirrelvoice    （语音设置、声纹、API key）"
  echo -n "确定删除？输入 yes 确认："
  read -r confirm
  if [ "$confirm" = "yes" ]; then
    rm -rf "$HOME/Library/Rime" "$HOME/.squirrelvoice"
    echo "    已删除"
  else
    echo "    已取消，用户数据保留"
  fi
else
  echo "==> 保留用户数据（如需一并删除：bash uninstall.sh --purge）"
fi

echo ""
echo "完成。请到 系统设置 → 键盘 → 输入法 里移除「鼠须管」列表项（注销/重启后自动消失）。"
