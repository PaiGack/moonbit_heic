#!/bin/sh
# Golden 固件防漂移：生成器比对已提交的真值表，crosscheck_* 用独立 JS 转录复核。
# 生成器内部会调用 moon fmt 格式化用于比较的副本，故 moon 需在 PATH 上。
set -eu

check() { node "scripts/$1" --check; }
cross() { node "scripts/$1"; }

# M3 基础固件（CABAC 码流 / 逆变换 / recon / residual）
check gen_m3_golden.mjs
check gen_recon_golden.mjs
check gen_residual_golden.mjs
cross crosscheck_residual.mjs
check gen_loopfilter_golden.mjs
cross crosscheck_loopfilter.mjs
check gen_syntax_golden.mjs
cross crosscheck_syntax.mjs
check gen_reconstruct_golden.mjs
cross crosscheck_reconstruct.mjs
check gen_frame_golden.mjs
cross crosscheck_frame.mjs
check gen_deblock_golden.mjs
cross crosscheck_deblock.mjs
check gen_frame2_golden.mjs
cross crosscheck_frame2.mjs
# 10-bit conformance + 12-bit upstream-encoded single-slice I frames
check gen_deep_golden.mjs
check gen_scaling_golden.mjs
cross crosscheck_scaling.mjs
