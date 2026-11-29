# MoonBPS 验收记录

## 本地结果

验证环境为 Windows、MoonBit `0.10.17+093cb8f9c`、Node.js 24.22.3、Python 3.13.7。验证产物使用合成字节文件。

| 验收项 | 结果 |
| --- | --- |
| 格式与静态检查 | `moon fmt --check`、`moon check --target all --deny-warn` 通过 |
| 目标实跑 | `wasm`、`wasm-gc`、`js` 各 58 项测试通过 |
| Wasm 示例 | 四类指令均出现；选出两步更新路径；组合、局部预览和整目标 CRC 通过 |
| Floating IPS v198 | 4 组样本双向运行；额外验证逐块生成策略产生的 4 份补丁 |
| 独立格式向量 | 43 字节补丁包含四类指令、带符号位移和重叠复制；在两个工具中还原 1,048,588 字节 |
| 版本更新 | 选中总计 89 字节的两步路径；同一对补丁合成为 65 字节，由 Floating IPS 和 MoonBPS 分别还原；四个局部窗口与整目标对照 |
| 磁盘传输 | 8,388,657 字节的补丁使用 4,093 字节的应用块，恢复 8,388,615 字节并逐字节对照 |
| 错误与并发 | 错误 CRC、错源、截断、越界历史和目的文件冲突均按预期处理。并发向同名位置提交仅一个成功 |
| 地址边界 | 验证超过 32 位的尺寸声明与完整 UInt64 操作数。以上为逻辑尺寸测试，磁盘实测规模见前面的传输记录 |
| Native | 静态检查通过；本机无 MSVC/Windows SDK，未运行 Native 单元测试。仓库保留 Linux Native CI 配置 |

[互操作原始结果 JSON](evidence/interop-v198-windows.json)

## 重跑步骤

```sh
moon fmt --check
moon check --target all --deny-warn
moon test --target wasm --deny-warn
moon test --target wasm-gc --deny-warn
moon test --target js --deny-warn
moon run cmd/demo --target wasm --deny-warn
moon build --target js --release --deny-warn
```

需要完整的独立互操作结果时，从 [Floating IPS v198 发布页](https://github.com/Sir-Walrus/Flips/releases/tag/v198) 获取相应平台的二进制，然后运行脚本。Windows 文件 `flips-windows.zip` 的本次 SHA-256 为 `802bfb315dca08a2f765dd6864472ecbb2b482681045c573d5e4b657b8e5295d`。

```sh
python tools/interop.py --flips /path/to/flips
```

脚本生成源、目标和对照补丁，运行两边的工具，逐字节比较输出，并在 `work/interop/` 保存运行证据。JSON 中的 SHA-256 用于复核样本，BPS 文件依照规范使用 CRC-32。

## 源码与历史

```sh
python tools/source_stats.py
git log --oneline --stat
git diff --check
```

行数工具统计 Git 跟踪的 `.mbt` 文件，分别展示运行代码与测试代码，跳过空行和整行注释。Git 历史保留各组件的可检查差异。
