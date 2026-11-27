# hevc 固件

从上游 [gen2brain/h265](https://github.com/gen2brain/h265) 的
`hevc/testdata/` 拷来的码流，加一帧上游编码器现造的单 slice 深位深 I 帧。
前三个用来验收 M2，后两个由 `hevc/decode/deep_frame_test.mbt` 做整帧逐样本对拍：

| 文件 | 覆盖的点 |
|---|---|
| `1080p.h265` | SPS 1920x1088、crop 后 1080、60x34 CTB 网格；Main 8bit 4:2:0；1 个 I 片 + 9 个 P 片 |
| `ctu64_128x128.h265` | 128x128、CTB 64、Main 8bit 4:2:0；PPS 开启 `sign_data_hiding`；IDR I + P 两片 |
| `tu8.h265` | 16x16、CTB 16、Main 8bit 4:2:0；最大 TU 8x8；带 prefix SEI；仅 1 个 I 片 |
| `10bit_128x128.h265` | 上游一致性码流，Main 10 4:2:0；整帧真值只取单 slice IDR 那一段 |
| `encoded12_64x64.h265` | 上游编码器现造，12 bit 4:2:0、单 slice I 帧；固件由 `scripts/export_deep_golden_test.go` 生成 |

前三个是 Main 8bit 4:2:0；后两个是 10/12 bit，逐样本对齐上游 Go 解码输出。
上游的 `main12_176x144.h265` 开了 WPP，仍在本端口范围外。
`extended_precision` range extension 也仍是范围外工具（上游 Main 10 不使用它）。
