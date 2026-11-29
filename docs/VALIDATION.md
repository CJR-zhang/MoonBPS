# MoonBPS 验收记录

## 本地结果

验证环境为 Windows、MoonBit `0.10.17+093cb8f9c`、Node.js 24.22.3、Python 3.13.7。验证产物使用合成字节文件。

| 验收项 | 结果 |
| --- | --- |
| 格式与静态检查 | `moon fmt --check`、`moon check --target all --deny-warn` 通过 |
| 目标实跑 | `wasm`、`wasm-gc`、`js` 各 63 项测试通过 |
| Wasm 示例 | 四类指令均出现；选出两步更新路径；组合、局部预览和整目标 CRC 通过 |
| Floating IPS v198 | 4 组样本双向运行；额外验证逐块生成策略产生的 4 份补丁 |
| 独立格式向量 | 43 字节补丁包含四类指令、带符号位移和重叠复制；在两个工具中还原 1,048,588 字节 |
| 版本更新 | 选中总计 89 字节的两步路径；在仅有两份补丁的目录合成为 65 字节，由 Floating IPS 和 MoonBPS 分别还原 120,536 字节；四个局部窗口与整目标对照 |
| 三段补丁链 | 输入目录中只有三份补丁。合成为 75 字节，Floating IPS 和 MoonBPS 两边均恢复 125,148 字节并逐字节核对。末级源 CRC 不兼容时拒绝生成结果 |
| 格式与元数据 | 独立向量跨 1/2/3 字节的整数编码边界，区分超宽量值和截断。在 CLI 文件路径完整往返 78,403 字节二进制元数据 |
| 补丁目录 | 320 个长路径可经 JSON 清单选路。重复路径、越界目标尺寸、缺失源文件和超预算均在读取补丁内容前报告。原有位置参数结果一致 |
| 存储块与验证窗口 | 补丁读块上限为 3 字节时，源与目标仍按 8 字节回放。默认整目标校验可在 5 字节窗口上限下完成 |
| 磁盘传输 | 8,388,657 字节的补丁使用 4,093 字节的应用块，恢复 8,388,615 字节并逐字节对照 |
| 错误与并发 | 错误 CRC、错源、截断、越界历史和目的文件冲突均按预期处理。并发向同名位置提交仅一个成功。注入清理错误时，已发布的结果仍成功，损坏补丁仍报告原始 CRC 错误 |
| 地址边界 | 除 UInt64 线格式测试外，实际读取 4,294,979,675 字节的 NTFS 稀疏源文件，从偏移 4,294,979,641 输出 34 字节，逐字节核对，SHA-256 一致 |
| 打包和嵌入 | 本地 `moon package` 通过。独立 MoonBit 消费模块从归档导入，在 Wasm 上验证生成、应用、预览和目标 CRC |
| Native | 本机类型检查通过。[0.2.0 的 Ubuntu 作业](https://github.com/CJR-zhang/MoonBPS/actions/runs/46282760289) 实跑通过 63 项测试 |

[互操作原始结果 JSON](evidence/interop-v198-windows.json) · [实际高位偏移 JSON](evidence/wide-offset-windows.json) · [格式边界 JSON](evidence/spec-interop-v198-windows.json) · [三段合成 JSON](evidence/chain-interop-v198-windows.json)

## 重跑步骤

```sh
moon fmt --check
moon check --target all --deny-warn
moon test --target wasm --deny-warn
moon test --target wasm-gc --deny-warn
moon test --target js --deny-warn
moon run cmd/demo --target wasm --deny-warn
moon build --target js --release --deny-warn
python tools/package_smoke.py
python tools/route_catalog_test.py
```

需要完整的独立互操作结果时，从 [Floating IPS v198 发布页](https://github.com/Sir-Walrus/Flips/releases/tag/v198) 获取相应平台的二进制，然后运行脚本。Windows 文件 `flips-windows.zip` 的本次 SHA-256 为 `802bfb315dca08a2f765dd6864472ecbb2b482681045c573d5e4b657b8e5295d`。

```sh
python tools/interop.py --flips /path/to/flips
python tools/spec_interop.py --flips /path/to/flips
python tools/chain_interop.py --flips /path/to/flips
```

脚本生成源、目标和对照补丁，运行两边的工具，逐字节比较输出，并在 `work/interop/` 保存运行证据。JSON 中的 SHA-256 用于复核样本，BPS 文件依照规范使用 CRC-32。

可选大文件回归通过 `python tools/wide_offset.py` 执行，需要支持稀疏文件的测试目录。它用独立生成的 30 字节 BPS1 补丁验证真实文件偏移，保留证据在 `work/wide-offset/`。该回归会顺序扫描整个逻辑源文件。

Wasm 示例和独立消费测试使用 MoonBit Wasm 编译及运行链。Node 文件 CLI 使用 JS 后端。

## 源码与历史

```sh
python tools/source_stats.py
git log --oneline --stat
git diff --check
```

行数工具统计 Git 跟踪的 `.mbt` 文件，分别展示运行代码与测试代码，跳过空行和整行注释。Git 历史保留各组件的可检查差异。
