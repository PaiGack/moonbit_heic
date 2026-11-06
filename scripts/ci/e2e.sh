#!/bin/sh
# 端到端冒烟：M5 CLI（16x16 I 帧，PSNR >= 45dB）与 M4 CLI（PNG/JPEG 容器自检）。
set -eu
node --test scripts/e2e/*.test.mjs
node scripts/e2e/gen_bench_fixture.mjs --check
node scripts/e2e/run.mjs --smoke --out scripts/e2e/report.json
node scripts/m4_cli_selftest.mjs
