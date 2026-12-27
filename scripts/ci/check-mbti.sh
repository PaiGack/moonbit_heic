#!/bin/sh
# 公开接口无漂移：moon info 重写 .mbti 后若仍有 diff，说明有改动没提交。
# 首行的生成器签名（`// Generated ...`）随 moonc 版本换过写法（rc1 与 rc3 不同），
# 不参与比较，否则换一次工具链就会把接口检查误判成漂移。
set -eu
moon info
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
drift=0
for f in $(git ls-files -- '*.mbti'); do
  git show ":$f" | tail -n +2 > "$tmp/old"
  tail -n +2 "$f" > "$tmp/new"
  if ! cmp -s "$tmp/old" "$tmp/new"; then
    echo "公开接口有变动：$f" >&2
    drift=1
  fi
done
if [ "$drift" != 0 ]; then
  echo "公开接口有变动：请本地执行 moon info 并提交 .mbti" >&2
  exit 1
fi
untracked=$(git ls-files --others --exclude-standard -- '*.mbti')
if [ -n "$untracked" ]; then
  echo "公开接口有新文件未提交：$untracked" >&2
  exit 1
fi
