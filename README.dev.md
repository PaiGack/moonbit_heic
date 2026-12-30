当前进度：M0（工程骨架）、M1（HEIF / ISOBMFF 容器）、
M2（HEVC 头解析：NAL / AnnexB / hvcC 分帧、位读取、VPS / SPS / PPS、
slice segment header）、M3（CABAC + 仅 I 帧解码）、M4（色彩转换 + PNG/JPEG
输出）与 M5（CLI + 端到端验收）均已完成。
所有字段与上游逐项对齐。M3 正自底向上
分层落地：CABAC 算术解码器（179 上下文、Table 9-4/9-46/9-47 逐条对齐）、
系数扫描表与逆变换基矩阵、反量化 / 2D 逆变换 / 35 种帧内预测（recon 层）、
残差系数语法 7.3.8.11（residual 层，真实 CABAC 码流对拍）、环路滤波内核
（loopfilter 层，整帧上游真值对拍）、CTU 级 CABAC 语法元素 7.3.8.2~7.3.8.10
（syntax 层：SAO / 帧内模式 / cu_qp_delta / cu_chroma_qp_offset / part_mode /
split·cbf 上下文与 8.4.2 MPM，真实 Go 编码器码流往返对拍）、CTU 空间状态
（geometry 层：6.5.2 MinTbAddrZs / 6.4.1 邻域可用性 / 8.6.1 qPY_PRED /
8.4.4.2.2 参考样本收集），第一次真正产出像素的单块重建链路
（reconstruct 层：把已验证的 geometry + recon + residual + CABAC 串成
「一段真实残差码流 → 一个变换块的像素」，逐样本对拍上游 reconstructPlane），
以及把它们接成整帧的 CTU quadtree/TU/PU 语法主循环（ctu 层：按 7.3.8 的
bin 顺序驱动 quadtree → CU → transformTree → transformUnit，每个变换块调
`reconstruct_block`）。`decode_i_frame` 对 8–16 bit、4:2:0 / 4:4:4 / monochrome
I 帧真正返回 `Yuv420p`（8 bit 每样本一字节，
9–16 bit 每样本两大端字节），与上游 `*_ref.yuv` 逐像素一致；
帧级去块（8.7.2）也已接进 decode 路径：CTU 主循环记录真实的 TU/PU 边界、
每 4×4 块 QP 与 cbf/noFilter，`deblock_frame` 据此只滤真正的边缘，
`encoder_lossy_32x32.h265` 的 109 个像素变化由上游完整解码 YUV 逐字节验收；
最后一层把 SAO 语法/应用、scaling list、PCM、transform skip、transquant
bypass、cu_chroma_qp_offset 全部接进 CTU 主循环与 decode 路径，14 帧端到端
固件（含 4032×3024 大图）逐像素 / 指纹对齐上游；多 slice、tiles 与 WPP
（波前并行）的解码随后补齐（见「未完成项修复指南」§2.1）。10-bit 一致性码流与
12-bit 上游编码码流的整帧 YUV 也逐样本对齐（见文末「深位深验证」）。

M1 只搬字节，不解码：给它一个 iPhone `.heic`，它告诉你「主图是哪个 item、
载荷在文件哪个偏移、多长、编码参数是什么」。

```moonbit
let heic = @heif.parse(data).unwrap()
let img = heic.primary_image().unwrap()
println("\{img.width}x\{img.height} @ \{img.bit_depth}bit")
// 载荷是切出来的字节，不是整份文件
let payload = heic.item_payload(img.id).unwrap()
```

命令行里看同一件事：

```bash
moon run cmd/heicinfo -- photo.heic
# photo.heic: 4032x3024 | hvc1 @ HEVC Main Still Picture 8bit 4:2:0 | BT.709 | payload 2.1MB
```

一个 item 走到片层头为止长这样——M3 从这里接着解 CTU：

```moonbit
let au = @hevc.parse_access_unit(img.payload, img.hvc_c.unwrap().param_sets,
                                  img.hvc_c.unwrap().length_size, false)
println("\{au.sps.cropped_width()}x\{au.sps.cropped_height()} @ \{au.sps.bit_depth_luma}bit, \{au.slices.length()} slice")
// 每个 slice 的头已经解好，data_offset 指向它自己的 slice data
for s in au.slices {
  println("\{s.header.slice_type} poc=\{s.header.pic_order_cnt_lsb} qp=\{s.header.qp_y}")
}
```

`parse_sps` 放行 4:2:0 / 4:4:4 / monochrome、8–16 bit 的 Main / Main 10 /
Main Still / RExt（`profile_idc` 1–4）：其余一概 `UnsupportedProfile(profile_idc~,
chroma_format_idc~, bit_depth_luma~)`，把拒绝的原因说清楚，而不是静默糊过去。
SPS range extension 的 `extended_precision`（transform range / Rice 上限 /
transform-skip 缩放同时改变）仍按 `Unsupported` 拒绝，Main 10 不使用它。

M3 的这几层都用上游 Go 的真值和独立生成的 golden 码流逐 bin / 逐值对拍：
CABAC 的 8400 个 bin 与独立算术编码器写的码流逐位一致；扫描表、变换矩阵、
1D 逆变换对齐上游断言；recon 层的 222000 个值与 Go 上游未导出函数零差异；
residual 层的 122488 个值（含 118 条真实 CABAC 码流逐系数解码）、loopfilter
层的 126834 个值（含 7 个整帧场景）、syntax 层的 1739 个值（含 1260 条帧内
模式真实码流往返）都与 Go 上游零差异；geometry 层的 14759 个值（36 组完整
MinTbAddrZs 表 / 6400 次邻域可用性 / 45 次 qPY_PRED / 9 组参考样本）与独立
JS 转录零差异，reconstruct 层的 17 个单块场景（luma+chroma、log2 2~4、
真实残差码流）由 MoonBit 侧用已验证内核逐样本复现上游解码器输出。整帧层把
13 个上游小 I 固件（16×16~64×64，含 quadtree 深度、4/8/16/32 TU、
cu_qp_delta、sign hiding、强帧内平滑、多 CTB 邻域）交给真实 Go 解码器
`DecodeNAL + Flush` 产出最终 planar YUV，并对其中 8 个带 `*_ref.yuv` 的
固件逐字节断言；MoonBit `decode_i_frame` 对这 13 帧逐像素 byte-exact
复现，trace 里 300 个变换块的坐标/模式/QP/cbf 由真实 `codingTreeUnit`
导出作调试 oracle。帧级去块另有一套端到端固件：真实 Go 解码器对 6 个单
slice I 帧分别产出「含去块 / 关去块」的整帧 YUV 并 hook 出去块前的真实
4×4 边界状态，其中 1 帧去块真生效（109 像素）、5 帧为 no-op 回归（4 帧带
`*_ref.yuv`）；MoonBit `decode_i_frame` 逐像素复现含去块 YUV，crosscheck
独立重算指纹、差异数与边界状态不变量。每层 golden 固件在 CI 里都有
`--check`，另有独立 JS 转录 crosscheck，手改一个字节就红。

M3 收尾这一层把交付清单里剩下的工具全部接通并端到端 byte-exact 验收：
SAO 语法（7.3.8.3，含 mergeLeft/mergeUp）与帧级应用（8.7.3，每 CTB 每分量
独立参数）、scaling list（7.4.5 派生 factors 表，8.6.3 进 dequant）、
PCM（7.3.8.7 / 8.4.4.1，pcmOffset 对齐后重启 CABAC 且保留上下文）、
transform skip、transquant bypass（cu_transquant_bypass_flag，残差直通
无缩放无变换）、cu_chroma_qp_offset。外加 1280×720 / 1920×1088 /
4032×3024 三档规模验收——Issue 要的「单张 iPhone 4032×3024 I 帧能解完不崩」
由真实 Go 解码器产出第一帧 planar YUV、MoonBit `decode_i_frame` 用 FNV-1a
checksum + 64 个探针逐样本对齐。固件共 14 帧：`sao.h265` /
`scaling_list.h265` / `pcm.h265` 带上游 `*_ref.yuv` 权威真值，
两帧 SAO 真生效（1226 / 5976 像素变化）由上游编码器生成、
`transquant_bypass_64x64` / `tskip_128x128` / `signhide_scaling_320x240`
等由真实 Go 解码器给真值；每层同样有 golden `--check` + 独立 JS
crosscheck（指纹 / FNV / 16384 个 scaling factor 值零差异）。

范围边界：接受 8–16 bit、4:2:0 / 4:4:4 / monochrome 的纯 I 帧，工具全部打开
也照解，多 slice / dependent slice、tiles、WPP 按 9.3.1 的子流切换逐段解码
（仍是单线程：并行没有做，但码流照解）。4:2:2 与 `separate_colour_plane`
按名拒绝。畸形码流一律 `DecodeError`，不 trap。


## M4：从 YUV 到能看的图

`decode_i_frame` 吐出 `Yuv420p` plane 之后，M4 把它变成 PNG / JPEG：

- `color/`：BT.601 / BT.709 / BT.2020 三套矩阵（`nclx` 的
  `matrix_coefficients` 选择）、limited / full range、4:2:0 最邻近上采样（4:4:4 / monochrome 无需上采样）、
  PQ / HLG 的最简 SDR 映射、alpha 平面合成。整数定点，尺寸一律 `Int64`。
- `image/`：MIAF 7.3.6.7 顺序——先 `clap` 裁剪，再 `irot`（0/90/180/270）、
  `imir`（水平/垂直），最后交给编码器。
- `io/png/`：自写 chunk 层，支持 RGBA8 / RGBA16，以及无 alpha 时的 RGB8 /
  RGB16（IHDR color type 2）、可控 DEFLATE 级别
  （复用 MoonBit core 的 `compress/zlib`）、CRC-32、以及 `colr`/`prof` 的
  ICC profile 原样塞进 `iCCP`。8 bit 源由 `--16bit` 扩成 16-bit 容器；
  9–16 bit 源默认走真 16-bit 编码，`--8bit` 才降采样。`pixi` 不参与这个决定，
  bit depth 由 SPS 说了算。
- `heic2png` 的 `-o` 指向一个不存在的上级目录时不会创建它，直接报
  `cannot write`（退出码 1）。
- `io/jpeg/`：自写 baseline 编码器，RGB→YCbCr→8×8 DCT→质量可调量化→
  标准 Huffman 表，4:4:4 无色度子采样，`0xFF` 字节填充，ICC 走 `APP2`。
  JPEG 没有 alpha 通道，编码前会把 RGBA 按 alpha 合成到白底
  （`c' = (c*a + 255*(255-a))/255`，整数近似），透明区域编码为白色，
  不再留黑边。

```bash
moon run cmd/heic2png -- photo.heic              # 默认 8-bit PNG
moon run cmd/heic2png -- --16bit photo.heic      # 16-bit 容器
moon run cmd/heic2png -- -f jpg -q 90 photo.heic out.jpg
```

（`--jpeg` 不是旗标；格式用 `-f/--format png|jpg|jpeg`，质量用
`-q/--quality 1..100`。解析表在 `cmd/convert/args.mbt`。）

`scripts/m4_cli_selftest.mjs` 把 M3 的真实 I 帧码流包成最小 HEIC，跑通
容器 → 解码 → 色彩 → 编码全链路，但只校验 PNG/JPEG 的容器标记与声明几何。
像素级验收走 `scripts/e2e/` 的独立 JS 参考实现，对 PNG 逐像素/PSNR 比较；
JPEG 目前没有外部独立解码的像素验收，这是已知的验证缺口。

## 为什么不再需要 `safe/`

上游 Go 的 `int` 是 64 位，MoonBit 的 `Int` 是 32 位。凡是可能越界的尺寸
一律声明成 `Int64`，用普通 `+ - * /` 直接算——操作数本来就是 64 位，
不可能在 2^31 处回绕：

```moonbit
100000 * 100000   // 1410065408（Int，错的）
100000L * 100000L // 10000000000（Int64，对的）
```

剩下的唯一问题是把 `Int64` 尺寸交给 `FixedArray::make` 时要收窄成 `Int`。
之前用 `safe/narrow` 在放不下时抛 `Overflow`，但真实输入到不了那条分支：

- `max_pic_size`（`hevc/headers.mbt`）把 SPS 宽高钉在 16384；`alloc_picture`
  另外设了更紧的解码预算（luma ≤ 16M 像素、总样本 ≤ 32M、平面字节 ≤ 64 MB），
  既挡住小文件触发 GB 级内存耗尽，也保证各平面及 RGBA / PNG 中间缓冲都落在
  32 位索引范围内，4032×3024 的实拍大图仍有余量；
- `ispe` 另有 `1<<20` 的 guard，`clap` 裁剪又被 `x + w > width` 框住；
- `slice_segment_address` 被 `num_ctbs` 限住，`data_offset` 是 RBSP 内的
  字节位置，都不可能超过文件本身；`entry_point_offsets` 只在 tiles/WPP
  时解析，换算回 RBSP 偏移后先查 `rbsp_off + 2 <= rbsp.length()` 才当索引。

也就是说，为「放不下」准备的检查，没有一个 HEIC 文件能触发；为它单独留一个
包、并要求今后每处收窄都过一遍检查，是在给不存在的输入做设计。现在收窄
直接写在分配点：

```moonbit
let out = FixedArray::make(out_size.to_int(), b'\x00')
```

`Int64` 仍旧保留：它是算术的正确宽度，也让日后若放宽尺寸上限时不必回头
重写每一处乘法。测试里的 32 位反例（`50000²×4` 回绕成 1410065408）保留，
用来钉住「为什么这些量是 `Int64`」，而不是证明 `narrow` 有用。

一个已知边界如实记在这里：`--16bit` 把 RGBA8 复制成 16bit 容器，16384²
的图正好让 `data.length() * 2` 落在 2^31，`to_int()` 会回绕。现在
`alloc_picture` 的 16M luma 预算在到达这一步之前就拒绝了 16384²，所以 CLI
路径踩不到它；若将来放宽预算，需要在 `to_rgba16` 上层同步加尺寸上限，不必
把检查铺回每一处收窄。

## M5：能真用起来的命令

```bash
heic2png photo.heic                       # → photo.png
heic2png photo.heic -o out.png            # 指定输出
heic2png -f jpg -q 90 photos/             # 目录批量，默认 4 任务并发
heic2png --16bit photo.heic               # 16-bit PNG 容器
heicinfo photo.heic                       # 元信息（M1 的预演命令）
```

MoonBit 里跑同一件事用 `moon run cmd/heic2png -- ...`、`moon run
cmd/heicinfo -- ...`。退出码按 Issue 约定：**0 成功 / 1 输入不可读 /
2 不支持的 profile / 3 解码失败**。错误一律打印到 stderr，不吞异常；
`@env.exit` 是干净退出，不会甩一栈 wasm 调用栈。输出走同目录临时文件 +
`rename`，写失败或中断不会留下半截产物，也不会破坏已有文件。无参数或
`--help` 打印用法并退出 0；命令行写错、文件读不了、输出写不了都归 1；容器或码流声明了超出 8..16 bit 的位深、4:2:2 /
`separate_colour_plane`、profile_idc 不在 1..4、P·B 帧，以及嵌套或畸形 grid
归 2；8..16 bit I 帧解坏了归 3。

`heic2png` 的目录批量用 `moonbitlang/core/async` 的 task group +
semaphore 限并发（`-j N`，默认 4）：每个 `.heic`/`.heif` 独立出图，
`-o` 只对单文件输入有效，最坏退出码作为进程状态。参数表在
`cmd/convert/args_test.mbt` 有单元测试；错误分类与退出码主要由
`scripts/e2e/` 覆盖，进程胶水在 `cmd/cli/`。

## 端到端验收（`scripts/e2e/`）

```bash
node scripts/e2e/run.mjs --smoke            # CI 冒烟：1 张 16x16，native 单后端
node scripts/e2e/run.mjs                    # 全量：5 张固件 + 4 后端耗时
node --test scripts/e2e/*.test.mjs        # harness 自测（参考转换/PNG 解码/PSNR）
```

`scripts/frame_golden.json` 里每个 case 都带**真实上游 Go 解码器**
（`DecodeNAL + Flush`, `-tags noasm`）输出的 planar YUV。`build_case.mjs`
把码流包成最小 HEIC，`run.mjs` 跑 MoonBit CLI 出 PNG，再拿一份**独立写的**
JS BT.709 limited-range YUV→RGB（`reference.mjs`，不是待测的 MoonBit
`color/` 代码）算出参考 RGBA，逐字节比 PSNR：确定性重建的帧是 `inf dB`
（完全相等），带量化噪声的 `qp_small.h265` 实测 **47.26 dB**，均高于
Issue 的 45 dB 线。报告里还带四后端 `convert()` 墙钟耗时与产物体积，
写成 `scripts/e2e/report.json`。CI 只跑 `--smoke`，不碰 4032×3024。

`heif-convert` / libheif 与 iPhone 实拍 `.heic` 的比对是「外部对照」那
条硬指标：本仓库的 CI 环境没有 libheif，也没有相机原图，所以 e2e 用
**上游 Go 解码器的 planar YUV 当权威真值**做同等的逐像素 PSNR；
真机 4032×3024 的对齐在 M3 的 `frame2_golden.json` 里以 FNV-1a
checksum + 64 探针逐样本验收过，不在 CI 重跑。

## 支持什么、不支持什么（与代码实际行为对齐）

**支持**：单帧静态图、**I 帧**、**8..16bit**、**4:2:0 / 4:4:4 / monochrome**、
HEVC Main / Main 10 / Main Still Picture / RExt（`profile_idc` 1..4）、HEIF 容器、
多 slice / dependent slice / tiles / WPP、`grid` + `dimg` 逐 tile 拼接（含逐 tile alpha）、
`cdsc` 关联的 Exif/XMP 原样读取与 `heicinfo` 展示、`nclx` 的
BT.601 / BT.709 / BT.2020 矩阵（含 limited / full range、PQ / HLG 最简
SDR 映射）、`irot` / `imir` / `clap`、`auxC` alpha、`colr`/`prof` 的 ICC
原样带进 `iCCP` / APP2、RGBA8 / RGBA16 PNG、质量可调的 baseline JPEG
（4:4:4，无子采样）。

**几处容易被文档说过头的细节**（以代码为准）：

- 带 `auxC` alpha 的图，PNG 出真 RGBA；JPEG 按 alpha 合成到白底
  （见 M4 一节），输出本身不含 alpha 通道。
- 没有 alpha 的图，PNG 写 IHDR color type 2（RGB，3 字节/像素；16-bit 为
  6 字节/像素），与 `heif-convert` 的形态一致。是否带 alpha 只看容器有没有
  声明 alpha 辅图，不看像素是否全不透明：上采样过的像素值完全不变，少的
  只是那个恒为 255 的通道。
- 没有 `nclx` 时，只有 VUI 的 `matrix_coefficients` 落在 1/5/6/9 才采信；
  VUI 的 transfer / range 只在矩阵被采信时才跟着用，否则整个退回
  BT.709 limited。所以「RAW 域 / `unspecified` 矩阵」的图会被当成 BT.709 解，
  而不是报错。
- `iloc` 的 `construction_method` 只认 0（文件）和 1（`idat`），2（item
  引用）直接 `Invalid`。
- `iloc` 的 `index_size != 0` 不拒（值被 `skip` 掉）；`extent_index` 不参与
  取载荷。
- `heicinfo` 的 profile 名读的是 `hvcC` 的 `profile_idc`，不读 SPS 的
  `general_profile_idc`：一个把 record 写成 Main、SPS 其实是 Main Still
  Picture 的文件会显示 Main。
- **4:4:4 + WPP 目前解不出来**：`heif/testdata/chroma444.heic`（320x240，4:4:4，PPS `entropy_coding_sync`）退出码 3
  （`HEVC I-frame decode failed`）。把该码流的 WPP 关掉、丢掉 entry point 后能正常出
  320x240 图，同尺寸 4:2:0 + WPP 的 `basic.heic` 也正常，所以问题出在「4:4:4 × WPP 子流
  切换」这一侧，不是 4:4:4 本身。见 `docs/未完成项修复指南.md` §2.2。

**不支持（明确列出，代码一律拒绝而不是解出似是而非的像素）**：

| 不支持 | 拒绝位置 / 退出码 |
|---|---|
| P / B 帧、运动补偿、DPB | `decode_i_frame` → `NotISlice` / 2 |
| 超出 8..16bit 的位深、profile_idc 不在 1..4 | `hvcC` + SPS 双层护栏 → 2 |
| 4:2:2、`separate_colour_plane` | `hvcC` + SPS 双层护栏 → 2 |
| 编码器、HEIC 视频序列 | 无此入口 |
| 嵌套 grid、tile 数/尺寸不一致的畸形 grid | `decode_grid` → 2 / 3 |
| `scc` / 3D / multilayer 扩展、`cross_component_prediction` | `parse_sps` / `parse_pps` → 2 |
| EXIF 方向解析（只读原始 TIFF，不解释 Orientation 字段） | 只认 `irot`/`imir` |
| 花式色度上采样（只有最邻近） | 固定行为 |
| 花式 HDR 色调映射（PQ/HLG 只做 1000-nit 最简映射） | 固定行为 |
| PNG 隔行 / 调色板 / JPEG 色度子采样 / 渐进 JPEG | 不产出 |
| 非 HEVC 的 HEIF（AV1 / JPEG / 未压缩） | `is_hevc` / 2 |

畸形码流一律显式 `DecodeError` / `Decode(3)`，不 trap——`heif/testdata/malformed/`
与 `hevc/malformed_test.mbt` 是这一条的回归用例。

## 对拍

`scripts/parity/dump.mjs` 比较两侧的 JSON dump，报**首个差异的位置和上下文**：

```bash
node scripts/parity/dump.mjs expected.json actual.json
node scripts/parity/dump.mjs --first-diff expected.json actual.json
```

结构化差异给出 `$.sps.pic_width_in_luma_samples` 这样的路径；
字节差异给出首个不同字节的索引和前后 8 字节的十六进制窗口。
格式约定见 `scripts/parity/README.md`。

M1 的固件在 `scripts/fixtures/heic/`：12 个样本（含 grid、10bit、4:2:2/4:4:4、
alpha、缩略图，以及一个手搓的几百字节最小合法文件）的容器 dump 与上游 Go
逐字段一致，`moon test` 里直接比字符串。畸形与截断输入在
`heif/testdata/malformed/`，两侧统一报 `invalid file` 且都不 trap。

## HEVC 专利提示

HEVC / H.265 受多个专利池（MPEG LA / Access Advance 等）覆盖。**本项目
不授予任何专利权利**，也不对「使用本解码器是否需要授权」作任何陈述。
上面的 MIT / Apache-2.0 只覆盖软件著作权，不覆盖标准必要专利。对外分发、
商用部署前请自行取得相应许可。

## 深位深验证（8–16 bit）

8–16 bit 的 `QpBdOffsetY/C`、反量化位移、帧内 substitute / clip、deblock
`beta/tc` 缩放、SAO 的 band shift / offset 上限、PCM 对齐都按样本深度走；
尺寸与位移仍是 `Int64` / `Int32`，只有在分配 byte plane 时才 `.to_int()`。
9–16 bit 的 plane 每样本写两个大端字节，颜色层把它归一到 16-bit RGBA，
PNG 直接写 IHDR bit depth 16；JPEG 只能 baseline 8 bit，由 `--8bit` 显式降采样。

真值来自上游 Go 解码器：`scripts/export_deep_golden_test.go` 拷进上游
`hevc/` 后用 `-tags noasm` 跑，产出 `scripts/deep_golden.json`；
`scripts/gen_deep_golden.mjs` 生成 `hevc/decode/deep_golden.mbt`，
`hevc/decode/deep_frame_test.mbt` 对两帧整帧 Y/Cb/Cr 逐样本断言。
两帧分别是上游 10-bit 一致性码流 `10bit_128x128.h265`（只取单 slice IDR）
与上游编码器现造的 12-bit 单 slice I 帧 `encoded12_64x64.h265`；
上游自带的 `main12_176x144.h265` 开 WPP，解码器已支持 WPP，只是没有整帧
golden 真值，所以不在逐样本断言之列。
`scripts/m4_cli_selftest.mjs` 另用 `deep10.heic` 验证 16-bit PNG、
`--8bit` PNG 与 JPEG 三条 CLI 路径。CI 的 `golden.sh` 会 `--check` 固件。

## 已知限制（性能记录）

`cmd/bench` 把同一张 64×64 I 帧 HEIC 编译进每个后端，测的是**完整
`convert()` 墙钟**（容器 → M3 → M4 → PNG），不含进程启动。以下为
`scripts/e2e/run.mjs` 在 CI 同款 debian 容器、MoonBit
`0.1.20261102`、debug 构建下的一次实测（数值随机器波动，只看量级）：

| 后端 | 解码耗时 | 可执行产物体积 |
|---|---|---|
| native | ~6.3 ms/call | 2 789 472 B |
| wasm | ~5.7 ms/call | 688 797 B |
| wasm-gc | ~4.3 ms/call | 408 071 B |
| js | ~42 ms/call | 731 784 B |

- **单线程**：按 Issue 的「放弃 WPP/tiles 并行」锁死并行，没有真线程 /
  Cond；tiles / WPP 码流照解，只是逐段串行解，`-j` 只并行**多个独立文件**。
- **SIMD 全废**：上游 7242 行汇编一行用不上，`v128` 重写推迟到 M5 之后。
- **js 后端明显慢**：数值按 JS 语义走，解码约为 native 的 6~7 倍耗时。
- **大图**：4032×3024 能解完不崩（M3 有 FNV checksum 验收），但 CI 不跑，
  e2e 冒烟只用 16×16。
- **CLI 的文件系统能力是 native / wasm only**：`@fs` / `@stdio` 在
  wasm-gc / js 目标上没有实现。`cmd/bench` 改用内嵌固件 + `println` +
  `@env.now`，因此四个后端都能编译和跑；但 `heic2png` / `heicinfo`
  这两个命令只在 native / wasm 上真正可用。这是 MoonBit 当前异步运行时的
  边界，不是解码器的边界。