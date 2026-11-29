#!/bin/sh
# 分组对照脚本的 CI 自检。
#
# CI 环境没有 heif-convert，也不应该要求有；这里只跑不需要参考解码器的那部分：
# 分组表 / 分组摘要 / 计划输出 / 「没有 heif-convert 时优雅跳过」的退出码与提示。
# 真跑像素对照的命令仍然写在 docs/testdata-官方工具对照.md 里，由本机执行。
set -eu

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

node --test scripts/compare_official.test.mjs

# 显式跳过：退出码 0，且不落地任何 results.json。
HEIC_COMPARE_WORK="$work" HEIC_COMPARE_SKIP=1 \
  node scripts/compare_official.mjs

test ! -e "$work/results.json"
