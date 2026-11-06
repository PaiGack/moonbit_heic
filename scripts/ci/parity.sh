#!/bin/sh
# 对拍脚本自测：单测 + 空 dump 自比对（两个入参相同，应判为一致）。
set -eu
node --test scripts/parity/*.test.mjs
node scripts/parity/dump.mjs \
  scripts/fixtures/empty_dump.json scripts/fixtures/empty_dump.json
