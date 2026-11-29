# scripts/

仓库里所有辅助脚本与 CI 相关脚本都放这里，不散落在根目录。

| 路径 | 作用 |
| --- | --- |
| `ci/` | CI 流水线调用的命令、`check-mbti.sh`、golden 与 e2e 校验、pre-commit hook |
| `e2e/` | M5 端到端验收（PSNR 报告、耗时曲线、CI 冒烟） |
| `parity/` | 对拍 harness，比较 MoonBit 与上游 Go 的 dump |
| `fixtures/` | 对拍与固件生成器的输入 |
| `gen_*.mjs` | 由已提交真值表生成 `hevc/**/*golden.mbt`；用 `--check` 防漂移 |
| `crosscheck_*.mjs` | 用独立 JS 转录复核真值表，不依赖 Go / 网络 |
| `export_*_test.go` | 拷进上游 Go checkout 重生成真值表的导出器；`export_deep_golden_test.go` 用 `-tags noasm` 导出 10/12 bit 整帧 YUV |
| `*_lib.mjs` | 多个脚本共用的转录实现 |
| `compare_official.mjs` | 用 libheif `heif-convert` 与本项目的 `heic2png` 逐一转换 `testdata/`，生成 `docs/testdata-官方工具对照.md`；`--report` 出分组摘要、`--plan` 列未对照的 fixture，两者都不需要参考解码器；缺 `heif-convert` 时跳过且不写 `results.json` |
| `compare_groups.json` / `groups.mjs` | 阶段验收的 fixture 分组（颜色 / 旋转 / 几何 / 容器 / 回归）与摘要渲染，只描述「看哪几张图」，不含任何基线数值 |
| `compare_official.test.mjs` | 上面两个的自检，由 `ci/compare-official.sh` 在 CI 里跑 |
| `m4_cli_selftest.mjs` / `build_m4_heic.mjs` | M4 端到端自检 |

命令一律从仓库根目录执行，例如 `node scripts/gen_m3_golden.mjs --check`、
`bash scripts/ci/golden.sh`。CI 直接复用本仓库云原生开发环境的镜像
（`.cnb.yml` 的 `docker.build` 指向 `.ide/Dockerfile`，按内容哈希缓存进本仓库
制品库），工具链已就位、不需要安装步骤，也不另造 CI 专用镜像；本地跑生成器
需保证 `moon` 在 PATH 上（部分生成器会调用 `moon fmt`）。
