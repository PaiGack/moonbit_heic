# testdata/analysis — 对照诊断夹具

这个目录保存 `docs/testdata-官方工具对照.md` 和 `docs/对齐官方实现方案.md` 用到的可复现诊断材料，不再放在 `/tmp`。

| 文件 | 用途 |
|---|---|
| `png.mjs` | 纯 JS PNG 解码 + 逐像素比较；`scripts/compare_official.mjs` 与这里的诊断脚本共用同一份实现。 |
| `diagnose.mjs` | 对已生成的对照 PNG 做方向与颜色归因：把项目输出做水平/垂直/180° 变换后与官方输出比 PSNR，并打印样本像素。 |
| `C001.y4m` | `heif-convert --quiet -o C001.y4m testdata/conformance/C001.heic` 生成的官方解码 YUV（4:2:0, 8-bit）。用来验证“官方 YUV → 601 full-range 整数公式 → 官方 PNG”这一证据链。 |

## 复现命令

```bash
# 先生成对照 PNG（输出到 /tmp/heic-official-compare/png/）
moon build --target native
HEIC_COMPARE_WORK=/tmp/heic-official-compare node scripts/compare_official.mjs --force --no-doc

# 方向归因：C042 / Issue 487
node testdata/analysis/diagnose.mjs --work /tmp/heic-official-compare \
  --pair C042.official.png C042.project.png \
  --pair Issue_487.official.png Issue_487.project.png

# 官方 YUV dump（如需重新生成）
heif-convert --quiet -o testdata/analysis/C001.y4m testdata/conformance/C001.heic
```

`diagnose.mjs` 的输入是 `compare_official.mjs` 写出的 PNG，不是 HEIC；不需要 MoonBit 工具链，只要 Node。
