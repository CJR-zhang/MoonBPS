# MoonBPS 技术事实资料

> 此文件由 AI 辅助整理，供本地核对、技术讨论和演示准备。官方报名表要求由参赛者本人撰写一页以内的 Markdown 申报说明。正式提交使用本人撰写的材料。[官方报名表](https://bxup9uklfcb.feishu.cn/share/base/form/shrcnWUMlgpbwHaXgzV7HmNhNhg) · [验收复核](docs/ACCEPTANCE.md)

## 1. 项目名称

**MoonBPS —— 面向 WebAssembly 与离线资产更新的 BPS1 补丁库**

## 2. 项目简介

地图、设备模型和前端资源经常以独立二进制文件分发。用户已经持有旧版时，重新分发完整文件会增加传输和存储成本。MoonBPS 将公开的 BPS1 补丁格式实现为可直接嵌入 MoonBit 与 WebAssembly 的库，并提供离线命令行。使用方可生成标准补丁、对照旧文件恢复新版、验证结果后发布，也可以从已有补丁选择多版本更新路线、合并两级补丁或读取目标中的局部区段。

## 3. 项目方向与通用性

方向为基础软件和二进制数据处理。输入是任意字节序列、标准 BPS1 文件以及提供随机访问的宿主存储。库不依赖特定文件后缀、业务字段、数据库表结构或单一设备。协议核心通过回调接入内存和文件，文件适配负责暂存与最终发布。WebAssembly 应用可在 MoonBit 模块内直接调用协议实现。

MoonBit 生态已有 VCDIFF、bsdiff 和 rdiff 等二进制差分项目。以 2026 年 11 月 29 日检索 Mooncakes 和 GitHub 的可见结果为限，检索了 `BPS`、`BPS1`、`beat patch` 和 `Floating IPS`，未找到可接入 MoonBit 的 BPS1 实现。现有近邻作品与 MoonBPS 的输入格式及互操作工具如下。流式应用、版本选路和范围读取是已有生态能力，细项和实测差异见 [生态对照](docs/ECOSYSTEM.md)。[MoonBit VCDIFF](https://mooncakes.io/docs/yangxixi00/moon_vcdiff) · [moonbsdiff](https://mooncakes.io/docs/BigSaltyMan/moonbsdiff) · [moonrdiff](https://mooncakes.io/docs/serikaonoe123/moonrdiff)

| 项目 | 对应格式和场景 |
| --- | --- |
| `moon_vcdiff` | VCDIFF 增量文件、窗口索引和区间解码 |
| `moonbsdiff` | BSDIFF40 生成、流式应用、版本路线清单，支持 Wasm GC |
| `moonrdiff` | rdiff 兼容签名、增量生成与补丁解码 |
| MoonBPS | 原生读写 BPS1，可与 Floating IPS 交换产物，并对 BPS1 发布链选路、合成与按区间预览 |

将 BPS1 引入 MoonBit 的直接收益是保留已有 `.bps` 产物和发布流程。桌面使用者可继续通过 Floating IPS 生成或应用补丁，同一份补丁可以交给 WebAssembly 模块或文件命令执行。合成仅需有序 BPS1 补丁。双补丁与三补丁用例均由 Flips 独立应用复核。rom-weaver 也提供 BPS1 应用和补丁合成，其文档中的合成流程使用原始镜像。[rom-weaver 合成说明](https://rom-weaver.com/docs/create-rom-patches/#build-from-patches-and-cheats) · [BPS1 规范](https://floating.muncher.se/byuu/bps/bps_spec.html) · [Floating IPS](https://github.com/Sir-Walrus/Flips)

## 4. 预期使用场景

| 使用者与输入 | 操作流程 | 交付结果与验收 |
| --- | --- | --- |
| **离线地图维护员**有现场旧地图包和总部发布的 `.bps` 文件，现场只能用本地磁盘 | 先用 `inspect` 检查补丁结构，再用 `apply` 分块读取补丁及旧包。程序校验源文件，按指令重放，目标校验通过后发布 | 产生一个新地图包。用独立参考工具的输出逐字节对照。旧包和已有同名文件保持完整，错误源包或损坏的补丁不产生新成品 |
| **资源发布工程师**有 A→B、B→C 与 A→C 等多个候选补丁，以及设备上的 A 版和目标 C 的指纹 | 按补丁文件大小选择满足跳数与下载预算的更新路径。需要一次交付时，用 `compose` 将前两份补丁重写为 A→C | 交付可以被独立工具应用的一份标准补丁。使用 A 恢复的 C 与逐级更新的 C 一致，合成阶段无需落出 B |
| **嵌入式 WebAssembly 资源浏览器**持有旧版资源和 BPS1 补丁，需要预览新版目录或资源头 | 将核心作为 MoonBit 模块引入，验证旧文件与补丁，按偏移读取新版目标经索引投影的指定窗口。在决定安装时调用完整重放或按窗验证目标 CRC | 预览输出只有指定字节，跨指令、重叠历史和查询窗口的结果可与完整还原后截取的字节对照。Wasm 示例可直接运行复验 |

## 5. 核心功能、技术路线与阶段验收

1. **标准读写**。实现 BPS1 头部、偏置变长整数、二进制元数据、`SourceRead`、`TargetRead`、`SourceCopy`、`TargetCopy`、源目标各自的相对游标和三段 CRC-32。读取目标历史允许合法重叠。对空文件、截断、边界外位移、过宽整数和资源预算给出明确结果。
2. **有界文件应用与补丁生成**。纯 MoonBit 使用 UInt64 表示文件偏移，并分开解析指令与标志位。源与补丁通过范围读，目标写入可回读的暂存区。历史重叠时从已经写出的字节取得至多一个种子周期，在当前块内展开。生成端提供内存差分与按块线性扫描两条路径，两者写出同一标准格式。
3. **多版本处理与嵌入**。在补丁目录中过滤并求最小下载字节路径，提供两级合成和目标范围预览。合成首先比对中间结果的尺寸及 CRC，然后将下游读取投影到上游区间。重复历史转换为前缀种子与目标历史复制，避免完整展开。范围预览和完整目标 CRC 分别验证。
4. **独立验收**。阶段一完成线格式和边界测试。阶段二完成 Wasm、Wasm GC、JS 后端及实际文件应用。阶段三用 Floating IPS v198 双向生成和应用，验证组合补丁、8 MiB 量级的字面量文件、并发发布和失败清理。本地已完成这三阶段。还验证了超过 32 位的真实文件偏移，并从发布候选包解出库，使用独立 MoonBit 模块运行 Wasm 示例。浏览器宿主是预期集成场景。Native 执行由 [Ubuntu CI](https://github.com/CJR-zhang/MoonBPS/actions) 验证。格式的全量行为与可配置执行边界见 [格式范围](docs/FORMAT.md)。

默认 I/O 块为 64 KiB。默认限制为单个补丁 64 MiB、源或目标各 16 GiB、元数据 1 MiB、100 万条指令，调用方可调整。16 GiB 是默认资源配置。实测源文件约 4 GiB，实际读取偏移超过 2³²。BPS1 线格式可表达更宽的值，UInt64 是本实现的量值边界。CRC-32 用于格式要求的内容完整性，发布者认证由集成方提供。[技术设计](docs/DESIGN.md) · [验收与复现](docs/VALIDATION.md)

## 6. 项目类型

**原创项目，依据公开规范独立实现。** 协议解析、编码、范围回放、两级合成、多版本选路和宿主适配为本项目代码。Floating IPS 用作独立互操作对照工具。

## 7. 参考项目、格式来源与许可证

| 参考资料 | 使用方式 | 许可证 |
| --- | --- | --- |
| [byuu 的 BPS File Format Specification](https://floating.muncher.se/byuu/bps/bps_spec.html) | 确认字节格式、四类指令和完整性要求 | 发布页标注 Public domain |
| [Floating IPS v198](https://github.com/Sir-Walrus/Flips/releases/tag/v198) | 通过测试脚本独立启动，以实际生成/应用验证互操作 | [GPL-3.0-or-later](https://github.com/Sir-Walrus/Flips/blob/v198/COPYING) |
| [MoonBPS](LICENSE) | 本项目源代码 | Apache-2.0 |

## 8. GitHub 仓库与有效提交

仓库地址为 [CJR-zhang/MoonBPS](https://github.com/CJR-zhang/MoonBPS)。主分支保留规范解析、执行、两类生成、文件适配、独立互操作、合成、选路、预览和验收材料等实际变更。可查看 [提交历史](https://github.com/CJR-zhang/MoonBPS/commits/main/) 和 [工作流结果](https://github.com/CJR-zhang/MoonBPS/actions)。
