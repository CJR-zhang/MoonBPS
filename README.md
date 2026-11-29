# MoonBPS

MoonBPS 是纯 MoonBit 的 BPS1 二进制补丁库。它读写标准 `.bps` 文件，可以在 WebAssembly 中嵌入，也可以通过 Node.js 命令行离线处理常规文件。适用对象包括地图瓦片包、设备模型文件和前端资源归档。

补丁、源文件和目标可以分别接入不同的存储。文件应用按块读取补丁和源文件，目标先写入临时文件，校验成功后发布。一个或多个 BPS 文件也可以作为版本发布目录的输入，用于计算传输路径、将有序补丁链合成为一个标准 BPS1 文件或读取目标的局部字节。

## 快速开始

本地验证使用 MoonBit 工具链 `0.10.17+093cb8f9c`、Node.js 24 和 Python 3.13。Python 用于开发验证。

```sh
moon run cmd/demo --target wasm
moon test --target wasm --deny-warn
moon build --target js --release --deny-warn
```

Wasm 示例使用仓库中的合成资产，覆盖创建、应用、选路、合成、预览和目标 CRC 校验。文件命令从仓库根目录运行，使用任意两个本地二进制文件即可生成补丁。

```sh
node bin/moonbps.mjs create old.bin new.bin update.bps
node bin/moonbps.mjs inspect update.bps
node bin/moonbps.mjs apply update.bps old.bin restored.bin --block-size 65536
```

| 命令 | 用途 |
| --- | --- |
| `create SOURCE TARGET PATCH [--metadata FILE]` | 内存索引策略，识别同位置数据、移动区段和目标重复数据 |
| `create-linear SOURCE TARGET PATCH [--metadata FILE]` | 按块扫描磁盘文件，复用同位置的相等区段；输出是标准 BPS1 |
| `inspect PATCH` | 校验补丁 CRC 和结构，输出尺寸、三段 CRC 和指令统计 |
| `metadata PATCH DEST` | 校验补丁后将原始元数据导出为二进制文件 |
| `apply PATCH SOURCE DEST [--block-size BYTES]` | 校验三段 CRC、按块应用补丁并发布新文件 |
| `compose FIRST SECOND [NEXT ...] PATCH` | 只输入补丁文件，把按顺序排列的链合成为单个补丁并保留最后一级的元数据 |
| `preview PATCH SOURCE OFFSET LENGTH DEST` | 校验补丁和源文件后读取目标区间，偏移和长度为十进制 |
| `route SOURCE TARGET-BYTES TARGET-CRC32 [--catalog FILE] [--scan-budget BYTES] [PATCH...]` | 从补丁目录为指定目标选路，目标 CRC 用 8 位十六进制表示 |

文件命令在支持硬链接的本地文件系统上发布结果，同名目的文件会保留。暂存清理失败时会提示对应路径，应用结果仍按发布操作判定。局部预览只验证实际源文件和补丁，整目标校验可调用 `VirtualImage::verify_target` 或执行 `apply`。

大批补丁可通过 `--catalog FILE` 传入。该文件须是 UTF-8 JSON 路径数组，例如 `["patches/a-b.bps", "patches/b-c.bps"]`。清单中的相对路径以清单所在目录为基准，可和命令行末尾的补丁路径一起使用。`--scan-budget BYTES` 可预检候选补丁的逻辑文件大小之和，超出预算会在读取补丁内容前报错。选路仍会检查每份候选补丁的 CRC 和结构。

## MoonBit 接入

在调用方项目中添加 `CJR-zhang/moonbps`，再在包配置中以 `@moonbps` 别名导入。版本列表见 [Mooncakes 模块页](https://mooncakes.io/docs/CJR-zhang/moonbps)。

```sh
moon add CJR-zhang/moonbps@0.2.0
```

```text
import {
  "CJR-zhang/moonbps" @moonbps,
}
```

```mbt
let old = b"static-map-v1"
let new = b"static-map-v2"
let wire = @moonbps.create(old[:], new[:])
let patch = @moonbps.parse(wire)
let restored = @moonbps.apply(patch, old)
```

使用 `open_patch` 和 `PatchStream::apply_to` 可通过 `Source`、`TargetStore` 回调接入实际存储。源和补丁读句柄应在校验至应用期间保持稳定。目标暂存器必须支持随机读取已写入的区间，调用方在成功返回后发布结果。

## 标准与边界

BPS1 的文件头、偏置变长整数、二进制元数据、四种指令、两个有符号相对游标、重叠目标复制和三段 CRC 都有实现与用例。源和目标的地址使用 UInt64；一般部署的默认上限为每个源或目标 16 GiB、补丁 64 MiB、元数据 1 MiB、100 万条指令。库调用方可调整资源限制。普通 `create` 在每个输入 64 MiB 的默认内存预算内使用索引。`create-linear` 用于更大的文件，补丁仍受资源上限约束。CRC-32 用于 BPS1 的内容完整性校验，签名与发布者认证由上层系统负责。[BPS1 原作者规范](https://floating.muncher.se/byuu/bps/bps_spec.html)

[生态对照](docs/ECOSYSTEM.md) · [格式范围](docs/FORMAT.md) · [技术设计](docs/DESIGN.md) · [验收复现](docs/VALIDATION.md) · [比赛验收复核](docs/ACCEPTANCE.md) · [技术事实资料](PROPOSAL.md) · [来源与许可证](THIRD_PARTY.md)
