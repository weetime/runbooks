# 910B4 一体化测试镜像：AISBench + 真实数据集

**只交付一个测试客户端镜像。** 测试人员无需克隆仓库、安装 Python、下载数据集或编辑评测配置。使用已有模型服务和 Docker 即可。镜像不包含推理引擎服务和模型权重，也不替你申请 NPU。

**已经导入镜像且本机已启动默认模型？** 在 Linux ARM64 测试机直接执行：

```bash
mkdir -p "$PWD/out"
docker run --rm --network host -v "$PWD/out:/out" 910b4-aisbench:20261214-v3 smoke
```

默认服务为本机端口 8000 的 `Qwen2.5-0.5B-Instruct`。终端逐项打印结果，详见 `out/<运行编号>/summary.json`。初次使用从第 1 节开始；[25 项测试矩阵](matrix.csv) 是扩展计划，**镜像 v3 只自动执行第 5 节的 7 项冒烟**。

## 1. 硬件与镜像

- 客户端：Linux ARM64、Docker Engine。测试镜像约 2.71 GB，CPU 发压，不挂 NPU、Docker socket 或模型权重，不需要特权容器。
- 服务端：参考环境为单张 910B4、vLLM Ascend、TP1、eager、32768 窗口。客户端通过 OpenAI 兼容接口访问服务。已有服务无需重启。
- 从资产管理员取得 `910b4-aisbench-20261214-v3.tar.gz` 和同名的 `.sha256` 校验文件。归档不在 GitHub，也不假定公共仓库能拉取。

如有镜像仓库权限，也可将管理员提供的完整地址设为 `REMOTE_IMAGE`，执行以下命令，核对摘要后跳到第 4 节：

```bash
docker pull "$REMOTE_IMAGE" &&
docker tag "$REMOTE_IMAGE" 910b4-aisbench:20261214-v3 &&
docker run --rm --network none 910b4-aisbench:20261214-v3 verify
```

离线方式在两个文件所在目录执行：

```bash
sha256sum -c 910b4-aisbench-20261214-v3.tar.gz.sha256 &&
docker load -i 910b4-aisbench-20261214-v3.tar.gz
export IMAGE=910b4-aisbench:20261214-v3
docker image inspect "$IMAGE" --format '{{.Architecture}} {{.Id}}'
docker run --rm --network none "$IMAGE" verify
```

校验失败不要继续。最后一条命令不需要模型服务，检查内置文件摘要和 AISBench 接口导入，成功打印 `OK: offline assets and AISBench API`。

| v3 交付标识 | 值 |
|---|---|
| 压缩归档 SHA256 | `a3795d4796849bf851bc70d7b8a5140508a318e9d2ecc55a86d5e46cf39a0ba2` |
| SWR manifest digest | `sha256:b62a3285e368590fd51bc2d6fb947d144b435ad960de51b91454d7063f3a04f5` |
| Docker 镜像 ID | `sha256:1c4f01a51560eee3ba04bfaaf09ec80593e4cd0fca83035b32f315e6f19f462f` |

## 2. 测试工具

内置 AISBench v3.1-20261013-master ARM64 构建、精度和流式性能配置、业务请求驱动、工具调用与会话回放、结果汇总。直接运行 `docker run --rm "$IMAGE" --help` 可查看入口。每次容器执行完即退出，不在宿主机安装依赖。

| 子命令 | 使用时机 |
|---|---|
| `verify` | 交付验包，断网也能运行 |
| `check` | 连接服务，检查输入、tokenizer 文件和模型 ID，不发推理请求 |
| `smoke` | 按 T01–T07 顺序跑一遍 |
| 第 5 节单项名 | 单独复测，只执行该项及必要前置门禁 |

## 3. 测试数据集

| 镜像内数据 | 使用范围 |
|---|---|
| GSM8K 普通版 train/test | 采用 AISBench demo 前 8 题，不是全量 1319 题评分 |
| ShareGPT V3 128 条固定子集 | 首条真实消息，观察自然结束和截断 |
| LongBench 128 条带答案子集 | 首条已提供上下文的问答，不含检索库 |
| PG-19 32K 档请求集 | 从首条前 64000 **字符**中取正文，替换摘要指令，长度以服务返回的 token 数为准 |
| Coding Agent 门禁集 | 2 个独立会话，各 3 轮；只回灌录制观察，不执行模型生成的命令 |

镜像内置默认模型的 tokenizer。其他模型在性能测试时只读挂载匹配版本的 tokenizer 目录（含 tokenizer.json、模板和必要词表），不能混用默认分词器。权重、全量 Agent、视觉、超长上下文和其他专项资产不在 v3 用例内。

## 4. 起服务

**v3 零触顶要求**：精度和性能用例均允许自然结束，关闭强制定长。使用专用 vLLM 实例，确保同一端口的 `/metrics` 可读，提供对应模型的 `vllm:request_success_total` 和 `finished_reason` 标签。不要混入其他流量。`check`、`smoke`、`performance`、`accuracy` 需要计数器；若经代理访问，请同端口转发 `/metrics`。

先在同一终端设置变量。默认服务使用如下配置：

```bash
export IMAGE=910b4-aisbench:20261214-v3
export MODEL=Qwen2.5-0.5B-Instruct
export PORT=8000
mkdir -p "$PWD/out"
docker run --rm --network host -e MODEL -e PORT "$IMAGE" check
```

`MODEL` 必须与服务 `/v1/models` 返回的 ID 相同。访问地址为本机回环，远端服务请使用已授权的本地转发。v3 不管理鉴权，不要为跑测试关闭生产鉴权或开放公网访问。

若**没有服务**，由服务管理员在已分配且安装好 vLLM Ascend 的环境另开终端，设置权重目录后参考以下命令，待服务就绪再执行上面的 check：

```bash
export MODEL_DIR=/path/to/weights
vllm serve "$MODEL_DIR" --served-model-name Qwen2.5-0.5B-Instruct \
  --host 127.0.0.1 --port 8000 --tensor-parallel-size 1 \
  --max-model-len 32768 --gpu-memory-utilization 0.75 --enforce-eager --enable-prefix-caching \
  --enable-auto-tool-choice --tool-call-parser hermes
```

只使用已授权资源，核对调度分配和节点实际 NPU 占用。其他模型按其模板选工具解析器。只在自己启动服务时负责测试后的服务清理。

## 5. 测试命令

**一键执行**（沿用第 4 节变量）：

```bash
docker run --rm --network host -e MODEL -e PORT -v "$PWD/out:/out" "$IMAGE" smoke
echo "exit=$?"
```

**七项独立复测**可逐行运行，每条命令都会生成独立目录。记录每条命令的退出码。

```bash
docker run --rm --network host -e MODEL -e PORT -v "$PWD/out:/out" "$IMAGE" accuracy
docker run --rm --network host -e MODEL -e PORT -v "$PWD/out:/out" "$IMAGE" performance
docker run --rm --network host -e MODEL -e PORT -v "$PWD/out:/out" "$IMAGE" sharegpt
docker run --rm --network host -e MODEL -e PORT -v "$PWD/out:/out" "$IMAGE" rag
docker run --rm --network host -e MODEL -e PORT -v "$PWD/out:/out" "$IMAGE" pg19
docker run --rm --network host -e MODEL -e PORT -v "$PWD/out:/out" "$IMAGE" tool
docker run --rm --network host -e MODEL -e PORT -v "$PWD/out:/out" "$IMAGE" agent
```

| 用例 | 命令名 | 实际负载 | 通过条件 |
|---|---|---|---|
| T01 数学精度 | `accuracy` | GSM8K C1，非流式，输出上限 4096 | 8 条预测成功且得分有效；不设模型准入分 |
| T02 解码性能 | `performance` | GSM8K C1，流式自然结束，上限 4096 | 8/8 成功、逐条长度及总量对账，读取 TTFT、TPOT 和吞吐 |
| T03 自然对话 | `sharegpt` | 1 条，最多 4096 输出 | 非空且自然结束，人工复核切题与复读 |
| T04 带文档问答 | `rag` | 1 条，最多 2048 输出 | 自然结束，去掉首尾空白后与任一标答完全一致 |
| T05 长文 | `pg19` | 1 个连续片段，最多 4096 输出 | 非空且自然结束，人工复核摘要；不代表 32K 验收 |
| T06 工具协议 | `tool` | 调用 lookup，按实际调用 ID 回灌结果 | 调用唯一、参数正确、最终答复包含返回值 |
| T07 编码会话 | `agent` | 先 T06，再 C1 回放，每轮上限 8192 | 两个会话均走完，6/6 轮有效；T06 未通过则不回放 |

v3 保留数据源。T03 追加单段四句叙述要求。T05 使用单段三句摘要，覆盖背景、事件和意义。句数是提示要求，人工复核时仍要看是否忠于原文。T04 额外在问题前引用标题出现在问题里的段落开头各 160 字符，要求只返回名称，不向模型提供标答。T07 在中间轮明确提示继续检查源文件，末轮要求简短汇报；模型仍须生成实际调用，提前结束不算通过。提示与输出策略改变，不能将 各版本 差异直接归因于性能优化。

**换模型**：把下面变量改为实际值。性能、check 和 smoke 需要对应 tokenizer，其他单项不需挂它。调整输出或窗口策略时需单独登记新版本。

```bash
export MODEL='your-served-model-id'
export PORT=8000
export TOKENIZER_DIR=/absolute/path/to/tokenizer
docker run --rm --network host -e MODEL -e PORT \
  --mount "type=bind,src=$TOKENIZER_DIR,dst=/tokenizer,readonly" \
  -v "$PWD/out:/out" "$IMAGE" smoke
```

## 6. 判据与复算

默认温度 0，T05 重复惩罚 1.05，其他项 1.0。默认每次请求最多输出 4096 token，T04 为 2048，T07 的回放每轮为 8192。输出达到预算或结束原因是 `length` 一律不通过。T01、T02 额外检查服务端结束计数差值（含预热），见 `accuracy-finish.json`、`performance-finish.json`，任何非 `stop` 增量都不能通过。新模型运行仍可能触顶，必须先做预算预检。

**连续复测**可在同一服务上执行以下命令。每轮结果写入独立的 `round-001/` 等目录，根目录的 `rounds.json` 记录计划次数及实际退出码。

```bash
docker run --rm --network host -e MODEL -e PORT -e REPEAT=3 -v "$PWD/out:/out" "$IMAGE" smoke
```

单项调参时可在镜像名前添加 `-e MAX_TOKENS=4096 -e REPETITION_PENALTY=1.05`。覆盖值对本次命令的所有场景生效，包括 Agent 的工具前置检查。调参结果与默认验收分开保存。

**发版复测**依次执行七条单项命令，再连续三轮。随后独立起服三次，每次只跑一轮 smoke。记录各实例 ID、完整响应及调用前后的 /metrics。默认模型单卡实测共 205 次正常结束，含 14 次预热及独立 agent 的工具前置。六轮 smoke 均为 7/7，所有正式命令的 length、abort、error、repetition 增量为零。单项精度 4/8，只用于核对链路。其他模型需重新验证。

T03–T05 和 Agent 对流式内容检查重复标题、行、段落、句子和循环片段，发现异常记失败。保留响应、流或轮次记录。检测为启发式规则，无法保证识别所有语义复读。

- **0 / PASS**：选中项达到冒烟判据。**1 / ERROR**：预检失败即停。单项执行出错时，若服务可用，继续本轮独立项，随后停止新轮次。**2**：命令参数错误。**3 / REVIEW**：有答案不符或未走完会话等需要复核的结果；工具未通过时 Agent 记 SKIP。
- `out/<运行编号>/` 内的 `summary.json` 是逐项结果，`meta.json` 记录模型及输入指纹。查看 `accuracy.log`、`performance.log`、`agent.log`、业务响应 JSON、`gate/turns.jsonl` 定位异常。不要公开含原文的结果目录。
- 准确率 = 答对题数 / 总题数。全窗输出吞吐 = 生成 token / 全窗秒数。会话覆盖率和轮次覆盖率分开算，5/6 轮有效不能写成两会话全部通过。T03–T06 不计入 AISBench 性能表。
- 扩展至标准矩阵前，冻结配方、样本 ID、预算和缓存状态。长文逐长度先过 C1，真实样本自然结束。P90/P95/P99 至少 64/128/662 独立样本，小样本只能报告观察值。
- 正式扩档停止线：吞吐增长不足 10%、TPOT P95 超过 100 ms、TTFT P95 超过同形状 C1 的 10 倍、错误率超 1%、持续排队或抢占、资源不足，任一触发即停。未执行记 not_run，不支持记 not_applicable。

## 7. 已知坑

| 表现 | 处理 |
|---|---|
| 容器找不到或架构错误 | 先核对镜像标签及 arm64 架构，再执行离线 verify |
| check 失败 | 确认模型 ID、端口、host 网络和本地转发；check 不验证生成质量 |
| 工具 HTTP 400 或空调用 | 先单跑 tool，检查模型聊天模板、工具支持和解析器 |
| 长文截断 | 计算模板后实际输入与输出预算之和；32768 窗口放不下 32768 输入再加 1024 输出 |
| 没有结果文件 | 确认挂载 /out 且目录可写；不挂载时 --rm 会连同容器删除结果 |
| RAG 不匹配 | 复核标答及额外解释；严格匹配不等同语义评分，回放不等同真实任务成功率 |
