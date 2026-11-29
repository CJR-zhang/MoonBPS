# MoonBPS 十一月赛本地验收复核

核对日期为北京时间 2026-11-29。现有代码、测试与可复现示例为初审提供了技术证据。报名材料仍缺可公开访问的 GitHub 仓库链接和参赛者本人撰写的申报书。项目达到正式验收可核验状态，还需要公开仓库上的 CI 结果和 Mooncakes 发布记录。评审结论由组委会作出。

## 资格初审

| 官方要求 | 本地核对 |
| --- | --- |
| GitHub 公开仓库，至少 10 个有效提交 | 本地 Git 已达到数量，仓库当前尚未公开。拟发布的仓库与模块命名空间为 `CJR-zhang`，公开默认分支提交历史待核 |
| 参赛者本人撰写一页以内的 Markdown 申报书 | 表单明确要求本人撰写，申报书禁止用 AI 编写。现有 [技术事实资料](../PROPOSAL.md) 供核对，正式文案待本人完成 |
| 八项内容，至少三个完整使用场景 | 技术资料已备题目、用途、场景、功能、来源等事实。正式文件需由本人组织叙述并填写自己的仓库 URL |
| 清楚说明真实需求、生态差异、路线和最终范围 | 原生 BPS1 输入输出、Flips 双向互操作、依赖目标历史语义的合成与区间读取，均有可复现证据 |

[十一月官网](https://moonbitlang.github.io/Hackathon2026/) · [官方报名表](https://bxup9uklfcb.feishu.cn/share/base/form/shrcnWUMlgpbwHaXgzV7HmNhNhg) · [官方项目说明样本](https://bxup9uklfcb.feishu.cn/wiki/Rm3PwCxC7iEwJtkK1xMcYHZkn36)

## 完工验收

| 章程与官网要求 | 核查结果 |
| --- | --- |
| MoonBit 主实现、项目结构清晰、关键功能可运行 | 协议解析、编码、生成、流式回放、合成、预览和选路均在 MoonBit。JavaScript 负责宿主 I/O |
| README 有使用说明并可复现，至少一个可运行示例 | README、Wasm 示例和独立消费包测试均可运行 |
| 关键路径有测试 | Wasm、Wasm GC、JS 各 60 项通过。真实参考实现互操作覆盖生成、应用、合成，另覆盖 CRC、截断、并发、清理失败、批量清单和存储块边界 |
| CI 覆盖检查、构建、测试 | 本地执行覆盖，工作流已配置。公开仓库的实际运行记录待验。Native 已静态检查，本机运行需 MSVC 和 Windows SDK |
| GitHub 公开且保留可追踪的有效开发记录 | 当前只有本地历史。公开后默认分支与开发记录仍要由主办方按规则核对 |
| OSI 许可证及上游来源说明 | Apache-2.0，规范与 Flips 参考来源记录在 [THIRD_PARTY.md](../THIRD_PARTY.md)。Flips 作为独立测试程序运行 |
| Mooncakes 发布 | 本地打包和独立 Wasm 消费测试通过。注册表未查到本模块，公开发布待完成 |

[正式赛事章程，参见第 5.1 节的申报与验收阶段](https://bxup9uklfcb.feishu.cn/wiki/Dx4Bwd6D1i3GfHkajQCcF7SznEd) · [逐项复验命令](VALIDATION.md)

## 需要能够解释和演示的技术事实

- **生态重合。** MoonBSDiff 已有流式应用、版本路线和 Wasm GC。MoonBPS 针对 BPS1 产物的直接消费，兼容 Flips，并按 BPS1 的目标历史语义实现两级合成与目标片段读取。VCDIFF、BSDIFF40 和 rdiff 分别有独立的文件格式。公开检索结论只覆盖 2026-11-29 可查到的结果。[MoonBSDiff](https://mooncakes.io/docs/BigSaltyMan/moonbsdiff) · [MoonBit VCDIFF](https://mooncakes.io/docs/yangxixi00/moon_vcdiff) · [moonrdiff](https://mooncakes.io/docs/serikaonoe123/moonrdiff)
- **标准覆盖与边界。** 四种指令、两个相对游标、合法重叠、原始元数据和三个 CRC 均有对应测试。BPS1 的线格式允许更宽整数，原作者的参考代码使用 UInt64。MoonBPS 在 UInt64 地址及配置预算内执行，过宽整数产生资源错误，截断产生格式错误。[BPS1 原作者规范](https://floating.muncher.se/byuu/bps/bps_spec.html)
- **实际复验。** 用 Flips 生成补丁让 MoonBPS 应用，再反向验证。把 A→B 与 B→C 两份补丁放进单独目录即可生成 A→C，再用 Flips 及原始 A 检验结果。相邻的 rom-weaver 也有 BPS1 合成，其文档流程需要原始镜像。回归样本为合成数据，覆盖协议与存储行为。[rom-weaver 合成说明](https://rom-weaver.com/docs/create-rom-patches/#build-from-patches-and-cheats)
- **本地维护。** 此轮复现了暂存目录清理失败掩盖原始结果的问题。修复后，同一注入试验同时确认已发布输出完整且退出成功、损坏补丁继续报告原始 CRC 错误。独立消费测试从打包产物解出库，另建模块并在 Wasm 中运行。

十一月官网将报名、验收日期交由最新官方通知。之前 MoonDLT 的退回邮件只说明该次申报的修改重审期限，对 MoonBPS 的报名或验收时间须查阅本期通知。规模留作工程证据，现有统计区分实现与示例、测试两部分。[十一月赛官网](https://moonbitlang.github.io/Hackathon2026/)
