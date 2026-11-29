# testdata 图片：官方 libheif 与本项目 heic2png 逐一对照

生成时间：2026-11-27T10:11:15.179Z

## 对照方法

- 官方工具：libheif 的 `heif-convert`（1.23.6），命令 `heif-convert --quiet -o <out.png> <input>`，默认参数，不指定解码器插件。
- 本项目：MoonBit 原生 CLI `heic2png`（`moon build --target native` 产出的 `heic2png.exe`），命令 `heic2png -o <out.png> <input>`，默认 8-bit PNG。
- 覆盖 `testdata/` 下全部 `.heic` / `.heif` / `.HEIC` 文件；`manifest.tsv` 只是期望值参考，不参与转换。
- 官方工具若一个文件含多张顶层图，会输出 `out-1.png`、`out-2.png`…；优先取与本项目主图尺寸一致的一张，否则取第一张，张数与所选序号记在“官方张数”列。
- 两侧 PNG 用纯 JS 解码（支持 8/16 bit、RGB/RGBA），16 bit 样本归一到 8 bit 后，只比较 RGB 三通道：PSNR（8-bit 满量程）、MAE、单通道最大绝对差、有任一通道不同的像素占比。两侧都按「容器有没有声明 alpha」选 RGB / RGBA（IHDR color type 2 / 6，见 #35），alpha 差异不计入上述指标。
- 失败侧记录退出码与 stderr 首行；两侧退出码语义不同（官方 1 为失败，本项目 1/2/3 分别为输入/不支持/解码失败），失败不计算像素指标。
- 本表**只用于诊断**：脚本没有 `--check`，不把任何一次 PSNR 固定成基线。验收按阶段看受影响的指标组（颜色组 / 旋转组 / 几何组 / 容器组 / 回归组，分组定义在 `scripts/compare_groups.json`，口径见 `docs/对齐官方实现方案.md` §1），用 `--report` 出分组摘要：
  ```bash
  node scripts/compare_official.mjs --report /tmp/heic-groups.md   # 用已有 results.json，不重跑转换
  node scripts/compare_official.mjs --plan                          # 只列还没对照的 fixture
  ```
- 缺少 `heif-convert` 或未构建 `heic2png` 时，脚本不写任何 `results.json`，打印缺什么、怎么装，退出码 2；设 `HEIC_COMPARE_SKIP=1` 则按设计跳过、退出码 0。CI 不跑像素对照，只跑不需要参考解码器的那部分自检（`scripts/ci/compare-official.sh`）。

## 环境与复现

- 系统：Debian GNU/Linux 13 (trixie)
- MoonBit：moon 0.1.20261119 (738607b 2026-11-19) ~/.moon/bin/moon moonc v0.10.22+124d61d05 (2026-11-19) ~/.moon/bin/moonc moonrun 0.1.20261119 (738607b 2026-11-19) ~/.moon/bin/moonrun；Node：v24.22.2
- 依赖安装（Debian/Ubuntu）：`apt-get install -y libheif-examples libheif-plugin-libde265`

```bash
moon build --target native
node scripts/compare_official.mjs
node scripts/compare_official.mjs --doc docs/testdata-官方工具对照.md
node scripts/compare_official.mjs --report /tmp/heic-groups.md
node scripts/compare_official.mjs --plan
# 抽样诊断：官方强制最近邻色度上采样
HEIC_COMPARE_WORK=/tmp/heic-nn node scripts/compare_official.mjs --file conformance/C001.heic --chroma nn --force --no-doc
```

原始机器可读结果在 `/tmp/heic-official-compare/results.json`（可通过 `HEIC_COMPARE_WORK` 改路径）。

## 汇总

共 77 个文件：两侧都出图 33，仅官方出图 28，仅本项目出图 0，两侧都失败 16。
两侧都出图且几何一致 32 张，其中 RGB 完全相同 0 张，PSNR ≥ 45 dB 1 张，PSNR < 45 dB 31 张；几何不一致 1 张；官方输出多张顶层图的文件 29 个。

### 差异归因（按观察到的现象）

1. **能力边界**：28 张仅官方能出图（多为多 slice / tiles / WPP、10-bit、4:4:4、多图层等本项目明确不支持的码流）；16 张两侧都打不开（容器损坏、主图不可读、AVC/layered HEVC 无解码插件）。逐文件见下表与 manifest 备注。
2. **系统性小差异**：两侧都出图且几何一致的图里，绝大多数集中在 42–44 dB、MAE 约 1.1–1.5、单通道最大差 7–11，且 94%–99% 的像素至少有一通道不同——量级稳定，像颜色矩阵回退、色度取样位置与整数取整的实现差异，而不是随机解码错误。本项目无 `nclx` 时固定回退 BT.709 limited，libheif 按其自身默认规则处理。
3. **不是色度插值**：抽样用 `heif-convert -C nn` 强制最近邻重跑 C001 / C013 / C042 / Issue 487，PSNR 分别为 42.13 / 43.32 / 6.83 / 12.91 dB，与默认参数完全相同；所以上述 42 dB 量级差异不能用“最近邻 vs 双线性”解释。
4. **两个离群值是方向映射错误，不是颜色也不是属性顺序**：`conformance/C042.heic`（`imir`）PSNR 6.83 dB、`camera/Issue 487.heic`（48 tile grid + `irot` 270°）PSNR 12.91 dB。把**本项目输出**做一次 180° 旋转后再与官方比较，分别达到 **42.13 dB / 52.84 dB**——前者正好是普通组的系统性颜色差异水平，后者说明 grid 拼贴顺序本身基本正确；单独的水平镜像 / 垂直镜像都到不了这个量级。成因是方向映射：90° 与 270° 的实现互换（`irot` 的 270° 被当成 90° 执行），以及 `imir` 的轴语义（官方 `Box_imir::parse()` 把 `axis & 1 == 0` 映射为 horizontal direction 的逐行 flip，而 `heif-info` 又把它显示成 “mirror: vertical”）。已推翻本表先前「对任一侧做镜像/旋转都不接近」的结论，证据链与修法见 `docs/对齐官方实现方案.md` §2.2。
5. **主图选择**：`conformance/C005.heic` 没有标记 primary，官方取 1280×720 的主图，本项目取 128×72 的缩略图，几何不一致；这类文件的“哪张算主图”两侧定义不同。
6. **元数据语义**：官方默认丢弃 ICC/Exif；本项目把 ICC 原样写进 `iCCP`。无 alpha 的图两侧都是 RGB（color type 2），有 `auxC` alpha 的图两侧都是 RGBA（color type 6），与 `heif-convert` 的形态一致。字节不可能相同，alpha 也不参与上述 PSNR。

## 逐文件结果

> 状态列为“官方 / 本项目”：✅ 出图（附退出码），❌ 失败（附退出码）；PSNR/MAE/最大差/差异像素 仅在两侧都出图且尺寸一致时填写。

### camera（13 张）

| 文件 | 清单预期 | 官方 | 本项目 | 官方张数 | 尺寸 | PSNR (dB) | MAE | 最大差 | 差异像素 | 备注 |
|---|---|---|---|---:|---|---:|---:|---:|---:|---|
| camera/cheers_1440x960.heic | 0 | ✅ 0 | ✅ 0 | 1 | 1440×960 | 39.13 | 1.96 | 29 | 99.7% | 颜色类型 2/6 |
| camera/exif-at-eof.heic | 2 | ✅ 0 | ❌ 2 | 1 | — | — | — | — | — | multi-slice / tiles / WPP are not implemented；项目: heic2png: camera/exif-at-eof.heic: multi-slice / tiles / WPP are not implemented |
| camera/IllegalArgumentException.HeifReader.processBoxes.heif | 1 | ❌ 1 | ❌ 1 | — | — | — | — | — | — | invalid HEIF container；官方: Could not read HEIF/AVIF file: Invalid input: Unexpected end of file；项目: heic2png: camera/IllegalArgumentException.HeifReader.processBoxes.heif |
| camera/IMG_1034.heic | 2 | ✅ 0 | ❌ 2 | 1 | — | — | — | — | — | multi-slice / tiles / WPP are not implemented；项目: heic2png: camera/IMG_1034.heic: multi-slice / tiles / WPP are not implemented |
| camera/IMG_2927.HEIC | 2 | ✅ 0 | ❌ 2 | 1 | — | — | — | — | — | multi-slice / tiles / WPP are not implemented；项目: heic2png: camera/IMG_2927.HEIC: multi-slice / tiles / WPP are not implemented |
| camera/IMG_2928.HEIC | 2 | ✅ 0 | ❌ 2 | 1 | — | — | — | — | — | multi-slice / tiles / WPP are not implemented；项目: heic2png: camera/IMG_2928.HEIC: multi-slice / tiles / WPP are not implemented |
| camera/IMG_2929.HEIC | 2 | ✅ 0 | ❌ 2 | 1 | — | — | — | — | — | multi-slice / tiles / WPP are not implemented；项目: heic2png: camera/IMG_2929.HEIC: multi-slice / tiles / WPP are not implemented |
| camera/Issue 263 dotnet.heic | 2 | ✅ 0 | ❌ 2 | 1 | — | — | — | — | — | multi-slice / tiles / WPP are not implemented；项目: heic2png: camera/Issue 263 dotnet.heic: multi-slice / tiles / WPP are not implemented |
| camera/Issue 437 (dotnet).heic | 0 | ✅ 0 | ✅ 0 | 1 | 4000×1848 | 56.08 | 0.16 | 1 | 47.3% | 颜色类型 2/6 |
| camera/Issue 487.heic | 0 | ✅ 0 | ✅ 0 | 1 | 3024×4032 | 12.91 | 44.77 | 241 | 100.0% | 颜色类型 2/6 |
| camera/NegativeArraySizeException.HeifReader.processBoxes.heif | 1 | ❌ 1 | ❌ 1 | — | — | — | — | — | — | invalid HEIF container；官方: Could not read HEIF/AVIF file: Invalid input: Invalid box size: Box si；项目: heic2png: camera/NegativeArraySizeException.HeifReader.processBoxes.he |
| camera/NegativeArraySizeException.ItemInfoBox.init.heif | 1 | ❌ 1 | ❌ 1 | — | — | — | — | — | — | invalid HEIF container；官方: Could not read HEIF/AVIF file: Invalid input: Unexpected end of file；项目: heic2png: camera/NegativeArraySizeException.ItemInfoBox.init.heif: inv |
| camera/NullPointerException.HeifPictureHandler.processBox.heif | 3 | ❌ 1 | ❌ 3 | — | — | — | — | — | — | cannot parse the HEVC access unit；官方: Could not decode image: Decoder plugin generated an error: Unexpected ；项目: heic2png: camera/NullPointerException.HeifPictureHandler.processBox.he |

### conformance（63 张）

| 文件 | 清单预期 | 官方 | 本项目 | 官方张数 | 尺寸 | PSNR (dB) | MAE | 最大差 | 差异像素 | 备注 |
|---|---|---|---|---:|---|---:|---:|---:|---:|---|
| conformance/C001.heic | 0 | ✅ 0 | ✅ 0 | 1 | 1280×720 | 42.13 | 1.49 | 8 | 99.2% | 颜色类型 2/6 |
| conformance/C002.heic | 0 | ✅ 0 | ✅ 0 | 1 | 1280×720 | 42.13 | 1.49 | 8 | 99.2% | 颜色类型 2/6 |
| conformance/C003.heic | 0 | ✅ 0 | ✅ 0 | 2 | 1280×720 | 42.13 | 1.49 | 8 | 99.2% | 颜色类型 2/6；官方 2 张，取第 1 张 |
| conformance/C004.heic | 2 | ✅ 0 | ❌ 2 | 10 | — | — | — | — | — | multi-slice / tiles / WPP are not implemented；项目: heic2png: conformance/C004.heic: multi-slice / tiles / WPP are not implemented；官方 10 张，取第 1 张 |
| conformance/C005.heic | 0 | ✅ 0 | ✅ 0 | 1 | geometry 1280x720 vs 128x72 | — | — | — | — |  |
| conformance/C006.heic | 2 | ✅ 0 | ❌ 2 | 1 | — | — | — | — | — | multi-slice / tiles / WPP are not implemented；项目: heic2png: conformance/C006.heic: multi-slice / tiles / WPP are not implemented |
| conformance/C007.heic | 2 | ✅ 0 | ❌ 2 | 5 | — | — | — | — | — | multi-slice / tiles / WPP are not implemented；项目: heic2png: conformance/C007.heic: multi-slice / tiles / WPP are not implemented；官方 5 张，取第 1 张 |
| conformance/C008.heic | 2 | ✅ 0 | ❌ 2 | 3 | — | — | — | — | — | no readable primary image；项目: heic2png: conformance/C008.heic: no readable primary image；官方 3 张，取第 1 张 |
| conformance/C009.heic | 0 | ✅ 0 | ✅ 0 | 1 | 1280×720 | 42.13 | 1.49 | 8 | 99.2% | 颜色类型 2/6 |
| conformance/C010.heic | 0 | ✅ 0 | ✅ 0 | 2 | 1280×720 | 42.13 | 1.49 | 8 | 99.2% | 颜色类型 2/6；官方 2 张，取第 1 张 |
| conformance/C011.heic | 0 | ✅ 0 | ✅ 0 | 1 | 1280×720 | 42.11 | 1.49 | 8 | 99.1% | 颜色类型 2/6 |
| conformance/C012.heic | 2 | ✅ 0 | ❌ 2 | 11 | — | — | — | — | — | multi-slice / tiles / WPP are not implemented；项目: heic2png: conformance/C012.heic: multi-slice / tiles / WPP are not implemented；官方 11 张，取第 1 张 |
| conformance/C013.heic | 0 | ✅ 0 | ✅ 0 | 2 | 300×300 | 43.32 | 1.33 | 8 | 97.8% | 颜色类型 2/6；官方 2 张，取第 1 张 |
| conformance/C014.heic | 2 | ✅ 0 | ❌ 2 | 4 | — | — | — | — | — | no readable primary image；项目: heic2png: conformance/C014.heic: no readable primary image；官方 4 张，取第 1 张 |
| conformance/C015.heic | 0 | ✅ 0 | ✅ 0 | 3 | 1280×720 | 42.13 | 1.49 | 8 | 99.2% | 颜色类型 2/6；官方 3 张，取第 1 张 |
| conformance/C016.heic | 0 | ✅ 0 | ✅ 0 | 2 | 1280×720 | 42.13 | 1.49 | 8 | 99.2% | 颜色类型 2/6；官方 2 张，取第 1 张 |
| conformance/C017.heic | 0 | ✅ 0 | ✅ 0 | 3 | 640×360 | 42.09 | 1.50 | 8 | 99.0% | 颜色类型 2/6；官方 3 张，取第 1 张 |
| conformance/C018.heic | 0 | ✅ 0 | ✅ 0 | 3 | 640×360 | 42.09 | 1.50 | 8 | 99.0% | 颜色类型 2/6；官方 3 张，取第 1 张 |
| conformance/C019.heic | 0 | ✅ 0 | ✅ 0 | 3 | 640×360 | 42.09 | 1.50 | 8 | 99.0% | 颜色类型 2/6；官方 3 张，取第 1 张 |
| conformance/C020.heic | 0 | ✅ 0 | ✅ 0 | 3 | 640×360 | 42.09 | 1.50 | 8 | 99.0% | 颜色类型 2/6；官方 3 张，取第 1 张 |
| conformance/C021.heic | 0 | ✅ 0 | ✅ 0 | 2 | 1280×720 | 42.13 | 1.49 | 8 | 99.2% | 颜色类型 2/6；官方 2 张，取第 1 张 |
| conformance/C022.heic | 2 | ✅ 0 | ❌ 2 | 5 | — | — | — | — | — | multi-slice / tiles / WPP are not implemented；项目: heic2png: conformance/C022.heic: multi-slice / tiles / WPP are not implemented；官方 5 张，取第 1 张 |
| conformance/C023.heic | 2 | ✅ 0 | ❌ 2 | 9 | — | — | — | — | — | multi-slice / tiles / WPP are not implemented；项目: heic2png: conformance/C023.heic: multi-slice / tiles / WPP are not implemented；官方 9 张，取第 1 张 |
| conformance/C024.heic | 0 | ✅ 0 | ✅ 0 | 2 | 1280×720 | 42.13 | 1.49 | 8 | 99.2% | 颜色类型 2/6；官方 2 张，取第 1 张 |
| conformance/C025.heic | 0 | ✅ 0 | ✅ 0 | 11 | 128×72 | 42.25 | 1.45 | 8 | 97.6% | 颜色类型 2/6；官方 11 张，取第 1 张 |
| conformance/C026.heic | 1 | ❌ 1 | ❌ 1 | — | — | — | — | — | — | invalid HEIF container；官方: File doesn't contain any images；项目: heic2png: conformance/C026.heic: invalid HEIF container |
| conformance/C027.heic | 1 | ❌ 1 | ❌ 1 | — | — | — | — | — | — | invalid HEIF container；官方: File doesn't contain any images；项目: heic2png: conformance/C027.heic: invalid HEIF container |
| conformance/C028.heic | 1 | ❌ 1 | ❌ 1 | — | — | — | — | — | — | invalid HEIF container；官方: File doesn't contain any images；项目: heic2png: conformance/C028.heic: invalid HEIF container |
| conformance/C029.heic | 1 | ❌ 1 | ❌ 1 | — | — | — | — | — | — | invalid HEIF container；官方: File doesn't contain any images；项目: heic2png: conformance/C029.heic: invalid HEIF container |
| conformance/C030.heic | 1 | ❌ 1 | ❌ 1 | — | — | — | — | — | — | invalid HEIF container；官方: File doesn't contain any images；项目: heic2png: conformance/C030.heic: invalid HEIF container |
| conformance/C031.heic | 1 | ❌ 1 | ❌ 1 | — | — | — | — | — | — | invalid HEIF container；官方: File doesn't contain any images；项目: heic2png: conformance/C031.heic: invalid HEIF container |
| conformance/C032.heic | 1 | ❌ 1 | ❌ 1 | — | — | — | — | — | — | invalid HEIF container；官方: File doesn't contain any images；项目: heic2png: conformance/C032.heic: invalid HEIF container |
| conformance/C034.heic | 0 | ✅ 0 | ✅ 0 | 1 | 1280×720 | 42.13 | 1.49 | 8 | 99.2% | 颜色类型 2/6 |
| conformance/C036.heic | 1 | ❌ 1 | ❌ 1 | — | — | — | — | — | — | invalid HEIF container；官方: File doesn't contain any images；项目: heic2png: conformance/C036.heic: invalid HEIF container |
| conformance/C037.heic | 1 | ❌ 1 | ❌ 1 | — | — | — | — | — | — | invalid HEIF container；官方: File doesn't contain any images；项目: heic2png: conformance/C037.heic: invalid HEIF container |
| conformance/C038.heic | 1 | ❌ 1 | ❌ 1 | — | — | — | — | — | — | invalid HEIF container；官方: File doesn't contain any images；项目: heic2png: conformance/C038.heic: invalid HEIF container |
| conformance/C039.heic | 2 | ✅ 1 | ❌ 2 | 2 | — | — | — | — | — | no readable primary image；项目: heic2png: conformance/C039.heic: no readable primary image；官方 2 张，取第 1 张 |
| conformance/C040.heic | 0 | ✅ 0 | ✅ 0 | 5 | 1024×576 | 42.13 | 1.49 | 8 | 98.9% | 颜色类型 2/6；官方 5 张，取第 5 张 |
| conformance/C041.heic | 1 | ❌ 1 | ❌ 1 | — | — | — | — | — | — | invalid HEIF container；官方: File doesn't contain any images；项目: heic2png: conformance/C041.heic: invalid HEIF container |
| conformance/C042.heic | 0 | ✅ 0 | ✅ 0 | 1 | 1280×720 | 6.83 | 100.08 | 255 | 100.0% | 颜色类型 2/6 |
| conformance/C043.heic | 0 | ✅ 1 | ✅ 0 | 1 | 1280×720 | 42.15 | 1.48 | 8 | 99.0% | 颜色类型 2/6 |
| conformance/C044.heic | 2 | ✅ 1 | ❌ 2 | 1 | — | — | — | — | — | no readable primary image；项目: heic2png: conformance/C044.heic: no readable primary image |
| conformance/C045.heic | 2 | ✅ 0 | ❌ 2 | 4 | — | — | — | — | — | multi-slice / tiles / WPP are not implemented；项目: heic2png: conformance/C045.heic: multi-slice / tiles / WPP are not implemented；官方 4 张，取第 1 张 |
| conformance/C046.heic | 0 | ✅ 0 | ✅ 0 | 1 | 1280×720 | 42.15 | 1.48 | 8 | 99.0% | 颜色类型 2/6 |
| conformance/C047.heic | 2 | ✅ 0 | ❌ 2 | 4 | — | — | — | — | — | multi-slice / tiles / WPP are not implemented；项目: heic2png: conformance/C047.heic: multi-slice / tiles / WPP are not implemented；官方 4 张，取第 1 张 |
| conformance/C048.heic | 2 | ✅ 0 | ❌ 2 | 1 | — | — | — | — | — | multi-slice / tiles / WPP are not implemented；项目: heic2png: conformance/C048.heic: multi-slice / tiles / WPP are not implemented |
| conformance/C049.heic | 2 | ✅ 0 | ❌ 2 | 1 | — | — | — | — | — | multi-slice / tiles / WPP are not implemented；项目: heic2png: conformance/C049.heic: multi-slice / tiles / WPP are not implemented |
| conformance/C050.heic | 2 | ✅ 0 | ❌ 2 | 6 | — | — | — | — | — | multi-slice / tiles / WPP are not implemented；项目: heic2png: conformance/C050.heic: multi-slice / tiles / WPP are not implemented；官方 6 张，取第 1 张 |
| conformance/C051.heic | 0 | ✅ 0 | ✅ 0 | 2 | 1280×720 | 42.13 | 1.49 | 8 | 99.2% | 颜色类型 2/6；官方 2 张，取第 1 张 |
| conformance/C052.heic | 2 | ✅ 0 | ❌ 2 | 1 | — | — | — | — | — | multi-slice / tiles / WPP are not implemented；项目: heic2png: conformance/C052.heic: multi-slice / tiles / WPP are not implemented |
| conformance/C053.heic | 0 | ✅ 0 | ✅ 0 | 2 | 1024×512 | 44.47 | 1.13 | 11 | 94.2% | 颜色类型 2/6；官方 2 张，取第 1 张 |
| conformance/MIAF001.heic | 0 | ✅ 0 | ✅ 0 | 1 | 1280×720 | 42.13 | 1.49 | 8 | 99.2% | 颜色类型 2/6 |
| conformance/MIAF002.heic | 2 | ✅ 0 | ❌ 2 | 1 | — | — | — | — | — | multi-slice / tiles / WPP are not implemented；项目: heic2png: conformance/MIAF002.heic: multi-slice / tiles / WPP are not implemented |
| conformance/MIAF003.heic | 2 | ✅ 0 | ❌ 2 | 1 | — | — | — | — | — | chroma format 3 (4:2:0 only)；项目: heic2png: conformance/MIAF003.heic: chroma format 3 (4:2:0 only) |
| conformance/MIAF004.heic | 0 | ✅ 0 | ✅ 0 | 1 | 1280×720 | 42.13 | 1.49 | 8 | 99.2% | 颜色类型 2/6 |
| conformance/MIAF005.heic | 0 | ✅ 0 | ✅ 0 | 1 | 1280×720 | 42.13 | 1.49 | 8 | 99.2% | 颜色类型 2/6 |
| conformance/MIAF006.heic | 0 | ✅ 0 | ✅ 0 | 1 | 1920×1440 | 42.82 | 1.49 | 7 | 99.6% | 颜色类型 2/6 |
| conformance/MIAF007.heic | 0 | ✅ 0 | ✅ 0 | 1 | 360×640 | 42.96 | 1.38 | 8 | 98.7% | 颜色类型 2/6 |
| conformance/multilayer001.heic | 3 | ✅ 1 | ❌ 3 | 1 | — | — | — | — | — | cannot parse the HEVC access unit；项目: heic2png: conformance/multilayer001.heic: cannot parse the HEVC access unit |
| conformance/multilayer002.heic | 3 | ✅ 1 | ❌ 3 | 4 | — | — | — | — | — | cannot parse the HEVC access unit；项目: heic2png: conformance/multilayer002.heic: cannot parse the HEVC access unit；官方 4 张，取第 1 张 |
| conformance/multilayer003.heic | 0 | ✅ 0 | ✅ 0 | 2 | 1024×512 | 44.47 | 1.13 | 11 | 94.2% | 颜色类型 2/6；官方 2 张，取第 1 张 |
| conformance/multilayer004.heic | 2 | ❌ 1 | ❌ 2 | — | — | — | — | — | — | no readable primary image；官方: Could not decode image: Error while loading plugin: No decoding plugin；项目: heic2png: conformance/multilayer004.heic: no readable primary image |
| conformance/multilayer005.heic | 3 | ✅ 1 | ❌ 3 | 1 | — | — | — | — | — | cannot parse the HEVC access unit；项目: heic2png: conformance/multilayer005.heic: cannot parse the HEVC access unit |

### libheif（1 张）

| 文件 | 清单预期 | 官方 | 本项目 | 官方张数 | 尺寸 | PSNR (dB) | MAE | 最大差 | 差异像素 | 备注 |
|---|---|---|---|---:|---|---:|---:|---:|---:|---|
| libheif/example.heic | 2 | ✅ 0 | ❌ 2 | 2 | — | — | — | — | — | multi-slice / tiles / WPP are not implemented；项目: heic2png: libheif/example.heic: multi-slice / tiles / WPP are not implemented；官方 2 张，取第 1 张 |

## 需要单独看的案例

- `camera/exif-at-eof.heic`：仅官方出图；项目：heic2png: camera/exif-at-eof.heic: multi-slice / tiles / WPP are not implemented
- `camera/IMG_1034.heic`：仅官方出图；项目：heic2png: camera/IMG_1034.heic: multi-slice / tiles / WPP are not implemented
- `camera/IMG_2927.HEIC`：仅官方出图；项目：heic2png: camera/IMG_2927.HEIC: multi-slice / tiles / WPP are not implemented
- `camera/IMG_2928.HEIC`：仅官方出图；项目：heic2png: camera/IMG_2928.HEIC: multi-slice / tiles / WPP are not implemented
- `camera/IMG_2929.HEIC`：仅官方出图；项目：heic2png: camera/IMG_2929.HEIC: multi-slice / tiles / WPP are not implemented
- `camera/Issue 263 dotnet.heic`：仅官方出图；项目：heic2png: camera/Issue 263 dotnet.heic: multi-slice / tiles / WPP are not implemented
- `conformance/C004.heic`：仅官方出图；项目：heic2png: conformance/C004.heic: multi-slice / tiles / WPP are not implemented
- `conformance/C006.heic`：仅官方出图；项目：heic2png: conformance/C006.heic: multi-slice / tiles / WPP are not implemented
- `conformance/C007.heic`：仅官方出图；项目：heic2png: conformance/C007.heic: multi-slice / tiles / WPP are not implemented
- `conformance/C008.heic`：仅官方出图；项目：heic2png: conformance/C008.heic: no readable primary image
- `conformance/C012.heic`：仅官方出图；项目：heic2png: conformance/C012.heic: multi-slice / tiles / WPP are not implemented
- `conformance/C014.heic`：仅官方出图；项目：heic2png: conformance/C014.heic: no readable primary image
- `conformance/C022.heic`：仅官方出图；项目：heic2png: conformance/C022.heic: multi-slice / tiles / WPP are not implemented
- `conformance/C023.heic`：仅官方出图；项目：heic2png: conformance/C023.heic: multi-slice / tiles / WPP are not implemented
- `conformance/C039.heic`：仅官方出图；项目：heic2png: conformance/C039.heic: no readable primary image
- `conformance/C044.heic`：仅官方出图；项目：heic2png: conformance/C044.heic: no readable primary image
- `conformance/C045.heic`：仅官方出图；项目：heic2png: conformance/C045.heic: multi-slice / tiles / WPP are not implemented
- `conformance/C047.heic`：仅官方出图；项目：heic2png: conformance/C047.heic: multi-slice / tiles / WPP are not implemented
- `conformance/C048.heic`：仅官方出图；项目：heic2png: conformance/C048.heic: multi-slice / tiles / WPP are not implemented
- `conformance/C049.heic`：仅官方出图；项目：heic2png: conformance/C049.heic: multi-slice / tiles / WPP are not implemented
- `conformance/C050.heic`：仅官方出图；项目：heic2png: conformance/C050.heic: multi-slice / tiles / WPP are not implemented
- `conformance/C052.heic`：仅官方出图；项目：heic2png: conformance/C052.heic: multi-slice / tiles / WPP are not implemented
- `conformance/MIAF002.heic`：仅官方出图；项目：heic2png: conformance/MIAF002.heic: multi-slice / tiles / WPP are not implemented
- `conformance/MIAF003.heic`：仅官方出图；项目：heic2png: conformance/MIAF003.heic: chroma format 3 (4:2:0 only)
- `conformance/multilayer001.heic`：仅官方出图；项目：heic2png: conformance/multilayer001.heic: cannot parse the HEVC access unit
- `conformance/multilayer002.heic`：仅官方出图；项目：heic2png: conformance/multilayer002.heic: cannot parse the HEVC access unit
- `conformance/multilayer005.heic`：仅官方出图；项目：heic2png: conformance/multilayer005.heic: cannot parse the HEVC access unit
- `libheif/example.heic`：仅官方出图；项目：heic2png: libheif/example.heic: multi-slice / tiles / WPP are not implemented
- `camera/IllegalArgumentException.HeifReader.processBoxes.heif`：两侧都失败；官方：Could not read HEIF/AVIF file: Invalid input: Unexpected end of file；项目：heic2png: camera/IllegalArgumentException.HeifReader.processBoxes.heif: invalid HEIF container
- `camera/NegativeArraySizeException.HeifReader.processBoxes.heif`：两侧都失败；官方：Could not read HEIF/AVIF file: Invalid input: Invalid box size: Box size (6 bytes) smaller than header size (8 bytes)；项目：heic2png: camera/NegativeArraySizeException.HeifReader.processBoxes.heif: invalid HEIF container
- `camera/NegativeArraySizeException.ItemInfoBox.init.heif`：两侧都失败；官方：Could not read HEIF/AVIF file: Invalid input: Unexpected end of file；项目：heic2png: camera/NegativeArraySizeException.ItemInfoBox.init.heif: invalid HEIF container
- `camera/NullPointerException.HeifPictureHandler.processBox.heif`：两侧都失败；官方：Could not decode image: Decoder plugin generated an error: Unexpected end of file；项目：heic2png: camera/NullPointerException.HeifPictureHandler.processBox.heif: cannot parse the HEVC access unit
- `conformance/C026.heic`：两侧都失败；官方：File doesn't contain any images；项目：heic2png: conformance/C026.heic: invalid HEIF container
- `conformance/C027.heic`：两侧都失败；官方：File doesn't contain any images；项目：heic2png: conformance/C027.heic: invalid HEIF container
- `conformance/C028.heic`：两侧都失败；官方：File doesn't contain any images；项目：heic2png: conformance/C028.heic: invalid HEIF container
- `conformance/C029.heic`：两侧都失败；官方：File doesn't contain any images；项目：heic2png: conformance/C029.heic: invalid HEIF container
- `conformance/C030.heic`：两侧都失败；官方：File doesn't contain any images；项目：heic2png: conformance/C030.heic: invalid HEIF container
- `conformance/C031.heic`：两侧都失败；官方：File doesn't contain any images；项目：heic2png: conformance/C031.heic: invalid HEIF container
- `conformance/C032.heic`：两侧都失败；官方：File doesn't contain any images；项目：heic2png: conformance/C032.heic: invalid HEIF container
- `conformance/C036.heic`：两侧都失败；官方：File doesn't contain any images；项目：heic2png: conformance/C036.heic: invalid HEIF container
- `conformance/C037.heic`：两侧都失败；官方：File doesn't contain any images；项目：heic2png: conformance/C037.heic: invalid HEIF container
- `conformance/C038.heic`：两侧都失败；官方：File doesn't contain any images；项目：heic2png: conformance/C038.heic: invalid HEIF container
- `conformance/C041.heic`：两侧都失败；官方：File doesn't contain any images；项目：heic2png: conformance/C041.heic: invalid HEIF container
- `conformance/multilayer004.heic`：两侧都失败；官方：Could not decode image: Error while loading plugin: No decoding plugin installed for this compression format: AVC (a suitable decoder plugin is openh264)；项目：heic2png: conformance/multilayer004.heic: no readable primary image
- `conformance/C005.heic`：几何不一致 geometry 1280x720 vs 128x72
- `camera/cheers_1440x960.heic`：PSNR 39.13 dB，最大差 29，差异像素 99.7%
- `camera/Issue 487.heic`：PSNR 12.91 dB，最大差 241，差异像素 100.0%
- `conformance/C001.heic`：PSNR 42.13 dB，最大差 8，差异像素 99.2%
- `conformance/C002.heic`：PSNR 42.13 dB，最大差 8，差异像素 99.2%
- `conformance/C003.heic`：PSNR 42.13 dB，最大差 8，差异像素 99.2%
- `conformance/C009.heic`：PSNR 42.13 dB，最大差 8，差异像素 99.2%
- `conformance/C010.heic`：PSNR 42.13 dB，最大差 8，差异像素 99.2%
- `conformance/C011.heic`：PSNR 42.11 dB，最大差 8，差异像素 99.1%
- `conformance/C013.heic`：PSNR 43.32 dB，最大差 8，差异像素 97.8%
- `conformance/C015.heic`：PSNR 42.13 dB，最大差 8，差异像素 99.2%
- `conformance/C016.heic`：PSNR 42.13 dB，最大差 8，差异像素 99.2%
- `conformance/C017.heic`：PSNR 42.09 dB，最大差 8，差异像素 99.0%
- `conformance/C018.heic`：PSNR 42.09 dB，最大差 8，差异像素 99.0%
- `conformance/C019.heic`：PSNR 42.09 dB，最大差 8，差异像素 99.0%
- `conformance/C020.heic`：PSNR 42.09 dB，最大差 8，差异像素 99.0%
- `conformance/C021.heic`：PSNR 42.13 dB，最大差 8，差异像素 99.2%
- `conformance/C024.heic`：PSNR 42.13 dB，最大差 8，差异像素 99.2%
- `conformance/C025.heic`：PSNR 42.25 dB，最大差 8，差异像素 97.6%
- `conformance/C034.heic`：PSNR 42.13 dB，最大差 8，差异像素 99.2%
- `conformance/C040.heic`：PSNR 42.13 dB，最大差 8，差异像素 98.9%
- `conformance/C042.heic`：PSNR 6.83 dB，最大差 255，差异像素 100.0%
- `conformance/C043.heic`：PSNR 42.15 dB，最大差 8，差异像素 99.0%
- `conformance/C046.heic`：PSNR 42.15 dB，最大差 8，差异像素 99.0%
- `conformance/C051.heic`：PSNR 42.13 dB，最大差 8，差异像素 99.2%
- `conformance/C053.heic`：PSNR 44.47 dB，最大差 11，差异像素 94.2%
- `conformance/MIAF001.heic`：PSNR 42.13 dB，最大差 8，差异像素 99.2%
- `conformance/MIAF004.heic`：PSNR 42.13 dB，最大差 8，差异像素 99.2%
- `conformance/MIAF005.heic`：PSNR 42.13 dB，最大差 8，差异像素 99.2%
- `conformance/MIAF006.heic`：PSNR 42.82 dB，最大差 7，差异像素 99.6%
- `conformance/MIAF007.heic`：PSNR 42.96 dB，最大差 8，差异像素 98.7%
- `conformance/multilayer003.heic`：PSNR 44.47 dB，最大差 11，差异像素 94.2%

## 结论

- 对照的结论按上表逐文件读取，不用聚合数字代替单张图的差异。
- 成功出图的差异应结合颜色类型、位深和 `manifest.tsv` 的码流属性解释：RGB/RGBA 与 alpha、位深归一化都会影响字节与指标，但不能替代逐像素 PSNR。
- 仅官方出图的条目反映本项目的解码范围限制，不是像素误差；两侧都失败的条目反映输入文件本身不可用。
