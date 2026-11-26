#!/bin/sh
# 公开接口无漂移：moon info 重写 .mbti 后若仍有 diff，说明有改动没提交。
set -eu
moon info
if ! git diff --exit-code -- '*.mbti'; then
  echo "公开接口有变动：请本地执行 moon info 并提交 .mbti" >&2
  exit 1
fi
untracked=$(git ls-files --others --exclude-standard -- '*.mbti')
if [ -n "$untracked" ]; then
  echo "公开接口有新文件未提交：$untracked" >&2
  exit 1
fi
