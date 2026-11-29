# MoonBPS 的生态对照

MoonBPS 的主要输入和输出是标准 BPS1 补丁。发布方可以沿用已有的 `.bps` 产物，并在 MoonBit 或 Wasm 中调用同一套解码、回放和验证代码。文件命令负责宿主 I/O，命令背后的协议行为也可由其他 MoonBit 项目直接调用。

## 已确认的重合与接口差异

| 项目 | 已确认的范围 | 与 MoonBPS 的接口关系 |
| --- | --- | --- |
| [MoonBSDiff](https://mooncakes.io/docs/BigSaltyMan/moonbsdiff) | BSDIFF40、流式应用、多跳选路与离线逐段应用、Wasm GC | 已覆盖多步更新计划与执行。MoonBPS 用 BPS1 指令的范围重写，将整条补丁链生成一个可独立分发、可由 Flips 应用的标准文件 |
| [MoonBit VCDIFF](https://mooncakes.io/docs/yangxixi00/moon_vcdiff) | RFC 3284 VCDIFF、窗口索引和区间解码 | 区间访问已有成熟用法。MoonBPS 将区间读取接入 BPS1 的目标历史引用与重叠复制 |
| [moonrdiff](https://mooncakes.io/docs/serikaonoe123/moonrdiff) | rdiff 兼容签名、增量生成及应用 | 通过 rdiff 产物交换数据。MoonBPS 可接入现有 `.bps` 文件和发布流程 |
| [Floating IPS v198](https://github.com/Sir-Walrus/Flips/releases/tag/v198) | 独立 BPS1 创建和应用工具 | 双方实际交换补丁。MoonBPS 将同一线格式作为 MoonBit 库接口提供，可用于 Wasm 与自定义范围存储 |
| [rom-weaver](https://rom-weaver.com/docs/create-rom-patches/#build-from-patches-and-cheats) | 浏览器 BPS1 操作和按顺序合成的流程 | 其公开说明的合成输入包含原始镜像。MoonBPS 的合成回归把输入限定为补丁文件，应用合成结果时再交给参考工具和原始字节 |

检索基于 2026 年 11 月 30 日公开可查的 Mooncakes 包和 GitHub 仓库。已检索 `BPS`、`BPS1`、`beat patch` 与 `Floating IPS`。生态对照以双方公开接口和下列复现为依据。

## 可复现的独立增量

1. **原生 BPS1 互操作。** Windows 回归用 Floating IPS 为多个数据布局产出补丁，由 MoonBPS 恢复逐字节相同的目标。MoonBPS 的内存生成和流式生成也由 Floating IPS 反向应用验收。
2. **只有补丁参与的合成。** 将 A→B 与 B→C 两份补丁放进只含这两份文件的目录。生成 65 字节的 A→C 后，Floating IPS 和 MoonBPS 分别从 A 恢复 120,536 字节的 C。合成过程基于 BPS1 指令的范围重写，目标历史可用较短的周期种子表示。扩展回归在仅含三份补丁的目录中生成 75 字节补丁，两种工具都恢复出 125,148 字节的相同目标。末级元数据保持不变。
3. **直接嵌入的范围查询。** 从已通过补丁与旧文件校验的虚拟目标读取指定窗口，结果可与整目标的相同区间核对。库可在 Wasm 中独立安装和运行。文件传输、范围查询和发布功能共用纯 MoonBit 的 BPS1 语义。

这些证据验证协议互操作和宿主接入行为。使用场景以项目内合成资产复现，发布场景中的真实数据由使用者提供。

[格式覆盖和执行边界](FORMAT.md) · [复验步骤](VALIDATION.md)
