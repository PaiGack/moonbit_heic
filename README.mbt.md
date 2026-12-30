# moonbit_heic

纯 MoonBit 的 HEIC / HEIF 容器解析 + HEVC I 帧解码 + PNG / JPEG 输出。
移植自 [gen2brain/h265](https://github.com/gen2brain/h265)（纯 Go 的 HEVC 视频 /
HEIC 图像编解码器），但只移植静态图片需要的子集；`preferred_target = "wasm"`。

详细实现记录见 [README.dev.md](README.dev.md)。

## 环境与安装

需要 MoonBit 工具链（`moonc` ≥ `1.0.0-rc3`，安装方式见
<https://www.moonbitlang.com/download/>）；跑 `scripts/` 下的对拍与端到端脚本
另需 Node.js（CI 用 24）。模块已发布到 mooncakes.io：

```bash
moon add PaiGack/heic                 # 作为库依赖
moon run cmd/heic2png -- photo.heic   # 在本仓库里直接跑命令行
```

## 能力边界（与上游对照）

上游 `h265` 是完整的视频编解码器；本仓库只做单张静态图转换，范围如下：

| 能力 | 上游 `gen2brain/h265` | 本仓库 |
|---|---|---|
| 解码位深 | 8–16 bit | 8–16 bit（>8 bit 输出真 16-bit PNG；SPS range extension 的 extended precision 仍不支持） |
| 色度格式 | 4:2:0 / 4:2:2 / 4:4:4 / monochrome | 4:2:0 / 4:4:4 / monochrome（4:2:2 与 `separate_colour_plane` 按名拒绝，属取舍，见「已知取舍」） |
| Profile | Main / Main10 / RExt 等 | Main / Main10 / Main Still Picture / RExt（`profile_idc` 1–4），4:2:0 工具集 |
| 帧类型 | I / P / B，运动补偿、DPB | 仅 I 帧 |
| 并行特性 | tiles / WPP / dependent slice | tiles / WPP / 多 slice / dependent slice 全部支持（解码仍是单线程，`-j` 只并行多个文件） |
| HEVC 工具 | PCM / lossless / scaling list / 大部分 range extensions | deblock / SAO / PCM / scaling list / transform skip / transquant bypass |
| 编码 | 8–12 bit intra 编码、HEIC 编码 | 无编码器 |
| SIMD | amd64 AVX2/AVX-512、arm64 NEON、riscv64 RVV | 无，单线程；`-j` 只并行多个文件 |
| HEIC 容器 | alpha / grid / clap / irot / imir / colr / Exif / XMP / 图像序列 / 缩略图 | alpha / grid（逐 tile 拼接）/ clap / irot / imir / colr / 缩略图；Exif/XMP 原样读取与展示，不解析内部字段；图像序列明确拒绝 |

带 `auxC` alpha 的图 PNG 输出真 RGBA；没有 alpha 的图写 RGB（IHDR color
type 2），与 `heif-convert` 一致。JPEG 会把 RGBA 按 alpha 合成到白底，
输出本身不含 alpha 通道。畸形码流与不支持的声明一律报错，不产出似是而非的像素。

## 快速开始

作为库用，两步拿到像素：

```moonbit
let heic = @heif.parse(data).unwrap()          // 容器层：box 树
let img = heic.primary_image().unwrap()        // 主图尺寸 / 位深 / hvcC
let png = @convert.convert(data, @convert.Options::default()).unwrap()
```

`@convert.convert` 串起容器 → 解码 → 色彩 → PNG/JPEG 整个流水线；
只要元信息就用 `@heif.parse` + `primary_image()`（见 `README.dev.md`）。

命令行：

```bash
moon run cmd/heic2png -- photo.heic                    # 默认 8-bit PNG
moon run cmd/heic2png -- -f jpg -q 90 photo.heic out.jpg
moon run cmd/heic2png -- --16bit photo.heic            # 8bit 源扩成 16-bit PNG 容器
moon run cmd/heic2png -- --8bit deep10.heic out.png    # 深位深源降为 8-bit PNG/JPEG
moon run cmd/heic2png -- -j 4 photos/                  # 目录批量
moon run cmd/heicinfo -- photo.heic                    # 容器元信息
```

退出码：**0** 成功 / **1** 输入或命令行错误 / **2** 不支持的 profile 或容器声明 /
**3** 解码失败。`-f/--format` 只接受 `png|jpg|jpeg`，`-q/--quality` 为 `1..100`。
9–16 bit 源默认直接写 16-bit PNG；`--8bit` 才降采样，`--16bit` 只把 8 bit 源
扩成 16-bit 容器（两者互斥）。JPEG 始终是 baseline 8 bit。输出先写同目录临时
文件再 `rename`，写入失败不会留下半截产物；解码器对 luma 像素 / 总样本 / 平面
字节设了内存预算（16M / 32M / 64 MB），覆盖 4032×3024 实拍图并挡住畸形头触发
GB 级分配。

## 已知取舍

能力表里「本仓库」那一列的空白，都是明确判定过、不是漏做：

- **4:2:2 不解码**：`chroma_format_idc == 2` 在 `hvcC` 与 SPS 两处按名拒绝（退出码 2）。
  7.3.8.9 的 4:2:2 色度变换块尺寸与 CTU 主循环里的色度几何要成套改，本轮不做；
  4:2:0 / 4:4:4 / monochrome 三种已交付。
- **没有编码器**：只解码，HEIC 写回不在范围内。
- **P / B 帧与 SIMD 汇编不移植**：静态图用不上帧间预测；汇编留待 `v128` 重写。
- **42–44 dB 的官方差异按设计保留**：无 `nclx` 且码流 VUI 未声明颜色时回退 BT.709
  limited，改成 601 full-range 会让 C001 从 42.13 dB 掉到 26.35 dB（见
  `docs/未完成项修复指南.md` §3.1）。
- **RExt extended precision 不支持**：`sps.extended_precision` 直接拒绝，8–16 bit
  普通路径已支持。

## 验收数据

数据来自仓库内报告，不是估算：

- `moon test`：340 项全部通过；`.mbti` 与格式由 `moon info && moon fmt` 保持无漂移。
- 逐层对拍上游 Go 真值：CABAC 8400 个 bin、recon 222000 个值、residual 122488 个值、
  loopfilter 126834 个值、syntax 1739 个值、geometry 14759 个值零差异；
  14 帧端到端固件含 4032×3024 大图。另有 10-bit 一致性码流与 12-bit 上游编码码流
  两帧整帧 YUV 逐样本对齐上游 Go（`scripts/deep_golden.json`）。
- 官方像素对照（`docs/testdata-官方工具对照.md`，libheif 1.23.6）：`testdata/` 77 个文件里
  61 个两侧都出图、**0 个仅官方能出图**，6 张逐像素一致——含 48-tile grid + `irot` 的
  `camera/Issue 487.heic`。其余 57 张集中在 42–44 dB，成因是按设计保留的颜色默认值差异
  （无 `nclx` 且码流 VUI 未声明时回退 BT.709 limited，改成 601 full-range 会掉到 26 dB）。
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

代码按解码流水线分层，依赖从底层向上层单向流动：

- `heif/`：HEIF / ISOBMFF 容器解析。遍历 box 树，定位主图、alpha 辅助图与缩略图，读取 `hvcC`、`ispe`、`colr`、`irot`、`clap` 等属性；`mdat` 只记录数据偏移。
- `hevc/`：HEVC 码流处理。从 NAL 单元、参数集和片头解析，到 CABAC 熵解码、变换/量化、帧内预测、去块与 SAO，最终输出解码后的 YUV 帧。
  - `hevc/bitreader/`、`hevc/headers/`：早期的占位包；实际解析入口在 `hevc/getbits.mbt` 和 `hevc/sps.mbt`。
  - `hevc/cabac/`、`hevc/dsp/`、`hevc/recon/`、`hevc/residual/`、`hevc/loopfilter/`、`hevc/syntax/`、`hevc/geometry/`、`hevc/reconstruct/`、`hevc/ctu/`：CABAC、变换、预测、残差、滤波及 CTU 级语法等解码阶段，各自可独立测试。
  - `hevc/decode/`：整帧 I 帧解码入口 `decode_i_frame`；8 bit plane 每样本一字节，
    9–16 bit 每样本两大端字节（与 PNG 16-bit 通道同布局），尺寸从 Int64 一路算到分配点。
- `color/`、`image/`：YUV→RGB 转换、色域与 transfer 处理、alpha 合成，以及 `irot`/`imir`/`clap` 等图像变换的渲染编排。
- `io/png/`、`io/jpeg/`：纯 MoonBit 编写的 PNG / JPEG 编码器。
- `cmd/`：命令行工具。`heic2png` 是完整转换命令，`heicinfo` 用于查看容器信息，`convert` / `cli` 拆分转换逻辑与文件 IO、批量并发，`bench` 用于各后端性能测量。
- `scripts/`：与参考实现比对的测试脚本、固件和端到端验收脚本。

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
- **派生图**：`grid` 的 `dimg` tile 按 raster 顺序解码后拼到画布上，
  最后一行/列按画布尺寸裁剪；alpha 优先取整图 `auxl`，否则逐 tile 取。
- **元数据**：`cdsc` 指向主图的 `Exif` / `mime` item 原样读出，
  Exif 去掉 4 字节 TIFF 头偏移，XMP 是完整 packet；`heicinfo --exif` /
  `--xmp` 可打印原文，内部字段仍不解析。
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

上游完整 LICENSE（含版权行 `Copyright (c) 2025 roticv` / `Copyright (c) 2026 Karpeles Lab Inc.`） [LICENSES/gen2brain-h265-MIT.txt](LICENSES/gen2brain-h265-MIT.txt)。
本仓库自身代码采用 Apache-2.0（见 `LICENSE`），但与移植部分一起分发时
上述 MIT 声明一并生效。

HEVC / H.265 受专利池覆盖。上述许可证只覆盖软件著作权，不覆盖标准必要专利；
本项目不授予任何专利权利，商用部署前请自行取得相应许可。
