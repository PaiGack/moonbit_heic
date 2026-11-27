# moonbit_heic

纯 MoonBit 的 HEIC / HEIF 容器解析 + HEVC I 帧解码 + PNG / JPEG 输出。
移植自 [gen2brain/h265](https://github.com/gen2brain/h265)（纯 Go 的 HEVC 视频 /
HEIC 图像编解码器），但只移植静态图片需要的子集；`preferred_target = "wasm"`。

详细实现记录见 [README.dev.md](README.dev.md)。

## 能力边界（与上游对照）

上游 `h265` 是完整的视频编解码器；本仓库只做单张静态图转换，范围如下：

| 能力 | 上游 `gen2brain/h265` | 本仓库 |
|---|---|---|
| 解码位深 | 8–16 bit | 8 bit |
| 色度格式 | 4:2:0 / 4:2:2 / 4:4:4 / monochrome | 4:2:0 |
| Profile | Main / Main10 / RExt 等 | Main / Main Still Picture（`profile_idc` 1 / 3） |
| 帧类型 | I / P / B，运动补偿、DPB | 仅 I 帧 |
| 并行特性 | tiles / WPP / dependent slice | 单 slice、单 tile、无 WPP |
| HEVC 工具 | PCM / lossless / scaling list / 大部分 range extensions | deblock / SAO / PCM / scaling list / transform skip / transquant bypass |
| 编码 | 8–12 bit intra 编码、HEIC 编码 | 无编码器 |
| SIMD | amd64 AVX2/AVX-512、arm64 NEON、riscv64 RVV | 无，单线程；`-j` 只并行多个文件 |
| HEIC 容器 | alpha / grid / clap / irot / imir / colr / Exif / XMP / 图像序列 / 缩略图 | alpha / clap / irot / imir / colr / 缩略图；grid、10bit、图像序列明确拒绝 |

带 `auxC` alpha 的图 PNG 输出真 RGBA；JPEG 会把 RGBA 按 alpha 合成到白底，
输出本身不含 alpha 通道。畸形码流与不支持的声明一律报错，不产出似是而非的像素。

## 快速开始

```bash
moon run cmd/heic2png -- photo.heic                    # 默认 8-bit PNG
moon run cmd/heic2png -- -f jpg -q 90 photo.heic out.jpg
moon run cmd/heic2png -- --16bit photo.heic            # 16-bit PNG 容器
moon run cmd/heic2png -- -j 4 photos/                  # 目录批量
moon run cmd/heicinfo -- photo.heic                    # 容器元信息
```

退出码：**0** 成功 / **1** 输入或命令行错误 / **2** 不支持的 profile 或容器声明 /
**3** 解码失败。`-f/--format` 只接受 `png|jpg|jpeg`，`-q/--quality` 为 `1..100`。

## 验收数据

数据来自仓库内报告，不是估算：

- `moon test`：252 项全部通过；`.mbti` 与格式由 `moon info && moon fmt` 保持无漂移。
- 逐层对拍上游 Go 真值：CABAC 8400 个 bin、recon 222000 个值、residual 122488 个值、
  loopfilter 126834 个值、syntax 1739 个值、geometry 14759 个值零差异；
  14 帧端到端固件含 4032×3024 大图。
- `scripts/e2e/REPORT.md`：5 张固件对独立 JS 参考的 PSNR，4 张 `inf` dB（逐字节相等），
  `qp_small.h265` 为 **47.26 dB**，均高于 45 dB 验收线。
- 四后端完整 `convert()`（容器 → 解码 → PNG）墙钟，64×64 I 帧，debug 构建：

  | 后端 | 耗时 | 产物体积 |
  |---|---|---|
  | native | ~6.3 ms/call | 2 789 472 B |
  | wasm | ~5.7 ms/call | 688 797 B |
  | wasm-gc | ~4.3 ms/call | 408 071 B |
  | js | ~42 ms/call | 731 784 B |

CI 只跑 `scripts/e2e/run.mjs --smoke`（16×16 单后端），性能数值随机器波动，只看量级。

## 工程结构

每个里程碑一个包，依赖方向单向：

```
heif/              HEIF / ISOBMFF 容器（M1），已实现
hevc/              NAL + 参数集 + 片层头 + AccessUnit，已实现
hevc/bitreader/    M0 占位读取器；真实解析走 hevc/getbits.mbt
hevc/headers/      M0 占位包；真实裁剪在 hevc/sps.mbt
hevc/cabac/        CABAC 算术解码器（M3 已实现，逐 bin 对拍）
hevc/dsp/          扫描表与逆变换基矩阵（M3 已实现）
hevc/recon/        反量化 / 2D 逆变换 / 帧内预测（M3 已实现，逐值对拍）
hevc/residual/     残差系数语法 7.3.8.11（M3 已实现，真实码流对拍）
hevc/loopfilter/   去块 8.7.2 + SAO 8.7.3（M3 已实现，均已接进 decode 路径）
hevc/syntax/       CTU 级 CABAC 语法元素 7.3.8.2~10（M3 已实现，真实码流往返对拍）
hevc/geometry/     CTU 空间状态 6.5.2/6.4.1/8.6.1/8.4.4.2.2（M3 已实现，逐值对拍）
hevc/reconstruct/  单块重建链路：残差码流→像素（M3 已实现，含 scaling/TS/bypass）
hevc/ctu/          CTU quadtree/TU/PU 语法主循环（M3 已实现，含 SAO/PCM/bypass 语法）
hevc/decode/       Yuv420p8 / decode_i_frame：整帧解码入口（M3 已接通全工具子集）
color/             YUV→RGB、色域、transfer、alpha（M4 已实现）
image/             irot/imir/clap 与 render 编排（M4 已实现）
io/png/            PNG 8/16bit 编码、zlib、iCCP（M4 已实现）
io/jpeg/           baseline JPEG、质量可调、APP2 ICC（M4 已实现）
cmd/convert/       M5 纯逻辑：CLI 参数、错误分类、完整转码管线
cmd/cli/           M5 进程胶水：文件/目录读写、批量并发、退出码
cmd/bench/         四后端解码耗时驱动（内嵌固件，无 fs/stdio 依赖）
cmd/heicinfo/      CLI：容器侦察（M1）
cmd/heic2png/      CLI：M1→M3→M4 端到端出 PNG/JPEG（M5 已接通）
scripts/parity/      对拍脚本 + 固件
scripts/e2e/         M5 端到端验收：PSNR 报告、耗时曲线、CI 冒烟
scripts/build_m4_heic.mjs / m4_cli_selftest.mjs   M4 端到端自检
```

## 容器层读到了什么

`heif` 走一遍 box 树就停手：`ftyp` / `meta` / `hdlr` / `pitm` / `iinf`+`infe` /
`iloc` / `iprp`(`ipco`+`ipma`) / `iref` / `idat`，`mdat` 只记偏移。

- **属性关联**：`ipma` 里的索引被解成每个 item 的属性集，重点读
  `hvcC`（含参数字节）、`ispe`、`pixi`、`colr`/`nclx`、`irot`/`imir`、`clap`、`auxC`。
  有 **essential** 关联指向本端不认识的属性时，该 item 标为 unsupported
  而不是装作能解。
- **主图选择**：`pitm` 说了算。缩略图靠 `thmb` 关系单独取
  （`thumbnail_of`），alpha 靠 `auxl` + `auxC` 的 URN 认
  （`alpha_of`），派生图靠 `grid` 的 `dimg` 关系找平铺块。
- **尺寸**：`ispe` 之外还有 `clap` 干净光圈，落在色度网格上才生效；
  `crop_rect` 的四个分母都先查过正负再除，畸形输入返回 `None` 而不是 trap。

## 开发

```bash
moon check --deny-warn
moon test
moon info && moon fmt     # 提交前跑一遍
node --test scripts/parity/*.test.mjs
node scripts/e2e/run.mjs --smoke
```

## 版权声明（MIT / Apache-2.0）

本工程移植自 [`gen2brain/h265`](https://github.com/gen2brain/h265) 的 Go 实现，它本身是
[`roticv/rust_h265`](https://github.com/roticv/rust_h265) 的 Go 移植。上游按
**MIT License** 发布，

上游完整 LICENSE 见 <https://github.com/gen2brain/h265/blob/master/LICENSE>。
本仓库自身代码采用 Apache-2.0（见 `LICENSE`），但与移植部分一起分发时
上述 MIT 声明一并生效。

HEVC / H.265 受专利池覆盖。上述许可证只覆盖软件著作权，不覆盖标准必要专利；
本项目不授予任何专利权利，商用部署前请自行取得相应许可。
