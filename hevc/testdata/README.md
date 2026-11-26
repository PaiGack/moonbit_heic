# hevc 固件

三个从上游 [gen2brain/h265](https://github.com/gen2brain/h265) 的
`hevc/testdata/` 拷来的码流，用来验收 M2：

| 文件 | 覆盖的点 |
|---|---|
| `1080p.h265` | SPS 1920x1088、crop 后 1080、60x34 CTB 网格；Main 8bit 4:2:0；1 个 I 片 + 9 个 P 片 |
| `ctu64_128x128.h265` | 128x128、CTB 64、Main 8bit 4:2:0；PPS 开启 `sign_data_hiding`；IDR I + P 两片 |
| `tu8.h265` | 16x16、CTB 16、Main 8bit 4:2:0；最大 TU 8x8；带 prefix SEI；仅 1 个 I 片 |

都是 Main（8bit 4:2:0），也就是本端口唯一接受的 profile。10bit 的码流
（如上游的 `10bit_128x128.h265`）不在这个集合里：`parse_sps` 会以
`UnsupportedProfile` 拒掉它，那是一条单测而不是固件。
