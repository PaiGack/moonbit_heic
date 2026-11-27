#!/bin/sh
# 端到端冒烟：M5 CLI（16x16 I 帧，PSNR >= 45dB）与 M4 CLI（PNG/JPEG 容器自检）。
set -eu
node --test scripts/e2e/*.test.mjs
node scripts/e2e/gen_bench_fixture.mjs --check
node scripts/e2e/run.mjs --smoke --out scripts/e2e/report.json
node scripts/m4_cli_selftest.mjs
# 无 colr（即 `unspecified colour`）时的颜色回退：与独立的 BT.709 limited
# 参考比较。解码器和 PNG 编码器都能全绿，只有画面被读错矩阵/range 时才会
# 掉下来——正式 #32 那次（42 dB → 26 dB）其它检查全过。
node scripts/ci/psnr.mjs angular_grad.h265 qp_small.h265
