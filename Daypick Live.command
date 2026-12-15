#!/bin/zsh
cd "${0:A:h}" || exit 1
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
npm run dev:mac || { echo "预览启动失败，请检查上方的信息。"; read -r "?按回车关闭"; }
