# runbooks

技术文章配套的复现手册。一篇文章一个目录,目录名与文章 slug 一致。

每个目录固定七节:硬件与镜像 · 测试工具 · 测试数据集 · 起服务 · 测试命令 · 判据与复算 · 已知坑。
各篇依赖与自测范围见对应 README；模型推理脚本需要第三方框架。

| 目录 | 配套文章 |
|---|---|
| [2026-12-25-qwen4-910b4-topology-offload](./2026-12-25-qwen4-910b4-topology-offload) | Qwen4-35B-A3B W4A8C8 单机 910B4-1 · 8 副本与 4P4D 部署配方 |
| [2026-12-26-deepseek-1214-910b4-dual](./2026-12-26-deepseek-1214-910b4-dual) | DeepSeek-V4.1-Flash-1214 W4A8 双机 910B4-1 · 双副本与 1P1D 部署配方 |
| [2026-12-16-aiperf](./2026-12-16-aiperf) | AIPerf 0.15.0 双架构离线镜像 · [24 项测试矩阵](./2026-12-16-aiperf/matrix.csv) · [配置示例](./2026-12-16-aiperf/config.example.yaml) |
| [2026-12-14-910b4-aisbench](./2026-12-14-910b4-aisbench) | 昇腾 AISBench · [Bash 编排脚本](./2026-12-14-910b4-aisbench/bench.sh) · [结果目录](./2026-12-14-910b4-aisbench/README.md#结果保存位置) · 6 项快速测试 + 18 项增强测试 · [测试矩阵](./2026-12-14-910b4-aisbench/matrix.csv) |
| [2026-08-12-deepseek-topology-tpot](./2026-08-12-deepseek-topology-tpot) | 按 SLO 档位选部署拓扑:DeepSeek-V4-Flash 在 16 张 910B4 上的六格实测 |
| [2026-08-10-qwen3-omni-realtime-capacity](./2026-08-10-qwen3-omni-realtime-capacity) | 实测 Qwen3-Omni-30B 带语音输出:A100 与昇腾 910B3/910B4 三方对比 |
| [2026-10-08-decision-models-910b3](./2026-10-08-decision-models-910b3) | 开源决策模型能替代 Jev 吗？12 个版本实测 |
| [2026-11-16-deepinfer-vllm-b300 脚本](./2026-11-16-deepinfer-vllm-b300/scripts) | [测试计划、矩阵、纪律、数据及镜像唯一入口：Issue #1](https://github.com/weetime/runbooks/issues/1) |

| [2026-12-01-gpustack-dynamo-hicache-ha](./2026-12-01-gpustack-dynamo-hicache-ha) | 从 KV Cache 复用到 P/D 分离：大模型多节点推理与故障恢复实践 |

| [2026-12-01-deepseek-dynamo-vllm-mooncake](./2026-12-01-deepseek-dynamo-vllm-mooncake) | DeepSeek-V4.1-Flash-1017 多实例部署：vLLM 与 Mooncake 共享 KV Cache |
