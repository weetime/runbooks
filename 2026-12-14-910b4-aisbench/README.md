# 910B4 推理测试：AISBench、真实对话、长文与 Agent

**首次执行**：在已部署模型的 Linux 测试机上准备外部资产 → 按第 4 节设置环境变量 → 执行第 5 节的 `check` 和 `smoke` → 查看 `out/<运行编号>/summary.json`。已有服务无需重启。

[25 项标准测试矩阵](matrix.csv) 是选点与验收计划。**脚本自动执行其中 7 个冒烟用例**，不自动跑全量精度、容量、多卡调优或 24 小时稳定性。仓库不托管数据集、权重、镜像、凭据和原始结果。只有仓库而没有外部资产，不能直接跑完整冒烟。

## 1. 硬件与镜像

- 参考环境：单张昇腾 910B4、ARM64 Linux、vLLM Ascend、TP1、32K 窗口。测试客户端也可单独运行在能通过本机回环访问服务的 Linux 主机。使用本机 Docker Engine，非远程 Docker。
- 服务端：使用已验证的模型推理镜像及匹配的驱动、CANN、权重。参考配置为 Qwen2.5-0.5B-Instruct、eager、Hermes 工具解析器。其他模型需按模板匹配解析器。
- 客户端：Python 3.9+ 标准库、Docker、外部 AISBench 镜像。参考版本为 v3.1-20261013-master 的 ARM64 构建，镜像内需有 `/benchmark`、`ais_bench`、`python3`、GSM8K demo 配置及流式聊天 API。脚本不拉镜像，不给客户端挂 NPU。
- 在授权窗口使用已分配的卡。集群先看调度分配，再看节点 `npu-smi info`；利用率为零不代表设备可用。不要在宿主机重复使用其他 Pod 的设备。

## 2. 测试工具

在仓库根目录执行：

```bash
cd 2026-12-14-910b4-aisbench
python3 --version
docker version
python3 scripts/run.py --help
```

| 文件 | 作用 |
|---|---|
| [scripts/run.py](scripts/run.py) | 检查依赖、生成配置、调用客户端、核对结果、返回退出码 |
| [configs/accuracy.py.in](configs/accuracy.py.in) | GSM8K demo，非流式，自然结束，输出上限 512 |
| [configs/performance.py.in](configs/performance.py.in) | 同一 demo，流式，固定输出 128，C1 |
| [scripts/agent_replay.py](scripts/agent_replay.py) | 在 AISBench 容器内按会话串行回放，校验工具参数、实际回复和反馈 ID |
| [matrix.csv](matrix.csv) | 各档长度、并发、样本量、工具、验收重点；非脚本配置文件 |

若镜像由离线包提供，先按资产方的清单核对哈希。Docker save 格式用 `docker load -i "$AIS_ARCHIVE"`，从输出填入镜像名及标签；不要将服务端 OCI 包当作客户端镜像。已安装可跳过导入。

## 3. 测试数据集

从数据管理员取得以下文件，保留目录层级。路径相对 `DATA_DIR`；无需复制进仓库。**正式集与冒烟子集分开管理。**

| 路径 | 必需内容 |
|---|---|
| `gsm8k/train.jsonl`、`gsm8k/test.jsonl` | 原始 GSM8K 普通版，每行有 question、answer；test 全集 1319 条，冒烟只用 demo 前 8 条 |
| `sharegpt/standard-sharegpt128.jsonl` | ShareGPT V3 固定子集，首条有非空 messages 数组，元素为 role/content |
| `rag/standard-rag128.jsonl` | LongBench 固定问答，messages 已含上下文和问题，answers 为可接受答案字符串数组 |
| `longcontext/32k/c4/requests.jsonl` | PG-19 真实连续原文，首行 question 含任务指令，至少 64000 字符；冒烟只取该字段前 64000 **字符** |
| `agent/agent_public_coding_gate.jsonl` | 两行，session_id 不同，context_mode 为 deltas_without_responses，turns 各 3 轮；首轮 messages 以 system 开始，后续每轮仅 1 条 user 录制观察 |

每个 JSONL 行为一个 UTF-8 JSON 对象。固定原始样本顺序，记录数据版本和选择规则。只有官方原始包时，须先由资产方完成筛选及上述格式转换；改名不能替代转换。Agent 回放**不执行模型生成的命令**，也不加载真实仓库。

## 4. 起服务

下列命令在同一 Bash 会话执行。把路径替换为本机绝对路径。客户端与服务使用相同版本的 tokenizer；仅挂载可信目录。不要把私有配置提交到仓库。

```bash
export DATA_DIR=/path/to/datasets
export TOKENIZER_DIR=/path/to/model-or-tokenizer
export AIS_IMAGE='your-aisbench-image:tag'
export MODEL='Qwen2.5-0.5B-Instruct'
export PORT=8000
docker image inspect "$AIS_IMAGE" --format '{{.Id}}'
```

若已有服务，直接使用它在 `/v1/models` 返回的精确 ID 设置 MODEL。否则，在**已分配单卡且装有推理框架的环境**执行以下参考命令，另开终端继续测试并重新导出以上变量：

```bash
export MODEL_DIR=/path/to/weights
vllm serve "$MODEL_DIR" --served-model-name "$MODEL" \
  --host 127.0.0.1 --port "$PORT" --tensor-parallel-size 1 \
  --max-model-len 32768 --gpu-memory-utilization 0.75 --enforce-eager \
  --enable-auto-tool-choice --tool-call-parser hermes
```

只支持无鉴权的本机 HTTP 回环接口。远程服务使用已授权的本地转发，不能通过关闭生产鉴权或把服务暴露到公网来适配。脚本不创建、删除或重启服务。

## 5. 测试命令

```bash
python3 scripts/run.py check && python3 scripts/run.py smoke
echo "exit=$?"
```

`check` 读取输入、计算文件哈希、检查 tokenizer 文件与本地镜像、访问模型列表；不发送推理。它不验证镜像内部 API、卡容量、工具解析器或答案质量。单项运行只检查本项所需资产。

| ID | 单项命令 | 实际执行 | 达标条件 |
|---|---|---|---|
| T01 | `python3 scripts/run.py accuracy` | GSM8K，C1，前 8 题 | 8 条预测均成功，评分在 0–100；不设模型准入分 |
| T02 | `python3 scripts/run.py performance` | AISBench 流式 C1，8 × 128 | 8/8 成功、共 1024 个输出 token，读到 TTFT、TPOT、吞吐 |
| T03 | `python3 scripts/run.py sharegpt` | 对话首条，最多 512 token | 非空且自然结束；人工看切题与复读 |
| T04 | `python3 scripts/run.py rag` | 带上下文问答首条 | 自然结束，去除回答首尾空白后与任一原始答案完全一致 |
| T05 | `python3 scripts/run.py pg19` | 长文片段首条 | 非空且自然结束，人工复核摘要；用 usage 记录真实长度 |
| T06 | `python3 scripts/run.py tool` | 请求 lookup，再按实际调用 ID 回灌固定值 | 单次合法调用、参数正确、最终回答包含返回值 |
| T07 | `python3 scripts/run.py agent` | 先 T06，再 C1 回放两会话，每轮最多 4096 token | 2 个会话走完且 6/6 轮有效；T06 未通过则不回放 |

T03–T06 直接请求聊天接口，不计入 AISBench 性能表。T07 使用 AISBench 流式客户端，后续轮带上本轮模型实际回答和下一条录制观察。不要把回放率写成代码修复成功率。

## 6. 判据与复算

每次运行输出独立目录，以终端的 `Results:` 为准。先看 `summary.json` 的逐项状态，再看 `meta.json` 的模型、输入哈希和客户端镜像 ID。AISBench 原始表在 `accuracy/*/results/`、`performance/*/performances/`；业务响应在对应 JSON，Agent 在 `gate/turns.jsonl` 及 `gate/summary.json`。产物可能含原文，限制访问。

- **0**：所有选中项达到冒烟判据，不意味着精度、并发容量或正式验收通过。
- **1**：预检或执行错误，停止后续派发。**2**：命令行参数错误。检查终端和对应日志。
- **3**：存在 REVIEW，例如自然回答触顶、原标答不符、Agent 提前结束。工具未通过时 Agent 标 SKIP。保留失败样本，不重复抽题凑数。
- 复算：准确率 = 答对数 / 题数；输出吞吐 = 总生成 token / 全窗秒数；回放覆盖率 = 有效轮数 / 计划轮数。例：8 题答对 4 题为 50%；1024 / 44.039 ≈ 23.25 token/s；5/6 轮有效不能写作 2 个完整会话。
- 正式扩档先冻结模型、模板、思考模式、预算、客户端、缓存状态和数据版本。每个长文长度先测 C1，真实数据自然结束，校验模板后输入加输出不超过窗口。32K 窗口放不下 32768 输入再加 1024 输出。
- 按矩阵逐档扩展。吞吐增长不足 10%、TPOT P95 超过 100 ms、TTFT P95 超同形状 C1 的 10 倍、错误率超 1%、持续排队或抢占、资源不足，任一触发即停。P90/P95/P99 至少 64/128/662 独立样本；冒烟不能判定可靠尾延迟。模型不支持记 not_applicable，缺资源或未执行记 not_run。

## 7. 已知坑

| 表现 | 处理 |
|---|---|
| 缺文件或模型 ID 不匹配 | 核对第 3 节目录、`curl -fsS "http://127.0.0.1:$PORT/v1/models"` 和 MODEL |
| AISBench 导入错误或找不到结果文件 | 核对镜像版本、工作目录、入口和输出布局；查看 accuracy.log、performance.log 或 agent.log |
| 工具 HTTP 400、无 tool_calls | 确认该模型支持工具、聊天模板和解析器匹配，先单独跑 T06 |
| 长度超限、截断或提前结束 | 核对实际窗口和 usage；变更预算作为新实验，保留旧结果，不静默裁样补数 |
| RAG 不匹配 | 人工复核标答及额外解释；严格匹配不等同语义评分，也不测向量库召回 |
| 容器输出属主不同 | 使用有 Docker 权限的专用测试账号，检查输出目录读写权限；不要全局放开权限 |

结束后仅停止本次自己启动的服务，核对调度资源与实际卡进程。验证范围：参考 B4 实验已执行分阶段流程；本目录通用入口使用历史结果做离线回放核对，未在所有模型或镜像版本上重新压测。
