# 910B4 一体化测试镜像：AISBench + 真实数据集

**只交付一个测试客户端镜像。** 测试人员无需克隆仓库、安装 Python、下载数据集或编辑评测配置。使用已有模型服务和 Docker 即可。镜像不包含推理引擎服务和模型权重，也不替你申请 NPU。

**已经导入镜像且本机已启动默认模型？** 在 Linux ARM64 测试机直接执行：

```bash
mkdir -p "$PWD/out"
docker run --rm --network host -v "$PWD/out:/out" 910b4-aisbench:20261214-v2 smoke
```

默认服务为本机端口 8000 的 `Qwen2.5-0.5B-Instruct`。终端逐项打印结果，详见 `out/<运行编号>/summary.json`。初次使用从第 1 节开始；[25 项测试矩阵](matrix.csv) 是扩展计划，**镜像 v2 只自动执行第 5 节的 7 项冒烟**。

## 1. 硬件与镜像

- 客户端：Linux ARM64、Docker Engine。测试镜像约 2.71 GB，CPU 发压，不挂 NPU、Docker socket 或模型权重，不需要特权容器。
- 服务端：参考环境为单张 910B4、vLLM Ascend、TP1、eager、32768 窗口。客户端通过 OpenAI 兼容接口访问服务。已有服务无需重启。
- 从资产管理员取得 `910b4-aisbench-20261214-v2.tar.gz` 和同名的 `.sha256` 校验文件。归档不在 GitHub，也不假定公共仓库能拉取。

如有镜像仓库权限，也可将管理员提供的完整地址设为 `REMOTE_IMAGE`，执行以下命令，核对摘要后跳到第 4 节：

```bash
docker pull "$REMOTE_IMAGE" &&
docker tag "$REMOTE_IMAGE" 910b4-aisbench:20261214-v2 &&
docker run --rm --network none 910b4-aisbench:20261214-v2 verify
```

离线方式在两个文件所在目录执行：

```bash
sha256sum -c 910b4-aisbench-20261214-v2.tar.gz.sha256 &&
docker load -i 910b4-aisbench-20261214-v2.tar.gz
export IMAGE=910b4-aisbench:20261214-v2
docker image inspect "$IMAGE" --format '{{.Architecture}} {{.Id}}'
docker run --rm --network none "$IMAGE" verify
```

校验失败不要继续。最后一条命令不需要模型服务，检查内置文件摘要和 AISBench 接口导入，成功打印 `OK: offline assets and AISBench API`。

| v2 交付标识 | 值 |
|---|---|
| 压缩归档 SHA256 | `db38a4af0b237f3bd3803a44708fd075556e609e1d4d47f79faeb28d89fac466` |
| SWR manifest digest | `sha256:aeebabea36c6b5953794ac55de1d78f32cacf92956b8f6c47185223f39036604` |
| Docker 镜像 ID | `sha256:ddc986392e2b4a841f5c6aa02b2c657c8100698dedd21292b35e9ac2ef8d34f8` |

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
| PG-19 32K 档请求集 | 首条含任务提示的前 64000 **字符**，长度以服务返回的 token 数为准 |
| Coding Agent 门禁集 | 2 个独立会话，各 3 轮；只回灌录制观察，不执行模型生成的命令 |

镜像内置默认模型的 tokenizer。其他模型在性能测试时只读挂载匹配版本的 tokenizer 目录（含 tokenizer.json、模板和必要词表），不能混用默认分词器。权重、全量 Agent、视觉、超长上下文和其他专项资产不在 v2 用例内。

## 4. 起服务

**v2 零触顶要求**：精度和性能用例均允许自然结束，关闭强制定长。使用专用 vLLM 实例，确保同一端口的 `/metrics` 可读，提供对应模型的 `vllm:request_success_total` 和 `finished_reason` 标签。不要混入其他流量。`check`、`smoke`、`performance`、`accuracy` 需要计数器；若经代理访问，请同端口转发 `/metrics`。

先在同一终端设置变量。默认服务使用如下配置：

```bash
export IMAGE=910b4-aisbench:20261214-v2
export MODEL=Qwen2.5-0.5B-Instruct
export PORT=8000
mkdir -p "$PWD/out"
docker run --rm --network host -e MODEL -e PORT "$IMAGE" check
```

`MODEL` 必须与服务 `/v1/models` 返回的 ID 相同。访问地址为本机回环，远端服务请使用已授权的本地转发。v2 不管理鉴权，不要为跑测试关闭生产鉴权或开放公网访问。

若**没有服务**，由服务管理员在已分配且安装好 vLLM Ascend 的环境另开终端，设置权重目录后参考以下命令，待服务就绪再执行上面的 check：

```bash
export MODEL_DIR=/path/to/weights
vllm serve "$MODEL_DIR" --served-model-name Qwen2.5-0.5B-Instruct \
  --host 127.0.0.1 --port 8000 --tensor-parallel-size 1 \
  --max-model-len 32768 --gpu-memory-utilization 0.75 --enforce-eager \
  --enable-auto-tool-choice --tool-call-parser hermes
```

只使用已授权资源，核对调度分配和节点实际 NPU 占用。其他模型按其模板选工具解析器。只在自己启动服务时负责测试后的服务清理。

## 5. 测试命令

**一键执行**（沿用第 4 节变量）：

```bash
docker run --rm --network host -e MODEL -e PORT -v "$PWD/out:/out" "$IMAGE" smoke
echo "exit=$?"
```

**单项复测**：把最后的 `smoke` 换成下表命令名。例如只跑 ShareGPT：

```bash
docker run --rm --network host -e MODEL -e PORT -v "$PWD/out:/out" "$IMAGE" sharegpt
```

| 用例 | 命令名 | 实际负载 | 通过条件 |
|---|---|---|---|
| T01 数学精度 | `accuracy` | GSM8K C1，非流式，输出上限 4096 | 8 条预测成功且得分有效；不设模型准入分 |
| T02 解码性能 | `performance` | GSM8K C1，流式自然结束，上限 4096 | 8/8 成功、逐条长度及总量对账，读取 TTFT、TPOT 和吞吐 |
| T03 自然对话 | `sharegpt` | 1 条，最多 4096 输出 | 非空且自然结束，人工复核切题与复读 |
| T04 带文档问答 | `rag` | 1 条，最多 4096 输出 | 自然结束，去掉首尾空白后与任一标答完全一致 |
| T05 长文 | `pg19` | 1 个连续片段，最多 4096 输出 | 非空且自然结束，人工复核摘要；不代表 32K 验收 |
| T06 工具协议 | `tool` | 调用 lookup，按实际调用 ID 回灌结果 | 调用唯一、参数正确、最终答复包含返回值 |
| T07 编码会话 | `agent` | 先 T06，再 C1 回放，每轮上限 4096 | 两个会话均走完，6/6 轮有效；T06 未通过则不回放 |

v2 保留原始样本、原文及标答。T04 额外在问题前引用标题出现在问题里的段落开头各 160 字符，要求只返回名称，不向模型提供标答。T07 在中间轮明确提示继续检查源文件；模型仍须生成实际调用，提前结束不算通过。提示与输出策略改变，不能将 v1/v2 差异直接归因于性能优化。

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

每轮输出预算 4096。输出达到预算或结束原因是 `length` 一律不通过。T01、T02 额外检查服务端结束计数差值（含预热），见 `accuracy-finish.json`、`performance-finish.json`，任何非 `stop` 增量都不能通过。新模型运行仍可能触顶，必须先做预算预检。

**v2 单卡实测示例**：使用默认模型在同一专用实例执行一次 `smoke`，7 项 PASS，退出码 0。前后服务计数差值：含两次预热共 29 次，length、abort、error、repetition 均为 0。此前执行过单项预检，非冷缓存基准。

| 用例 | 观察结果 |
|---|---|
| T01 | 8 次成功，3/8 答对（37.5%）。PASS 仅说明链路完整、未触顶，并非精度达标 |
| T02 | 8/8，平均 TTFT 99.0 ms、TPOT 39.6 ms，输出 25.136 token/s |
| T03 / T05 | ShareGPT 650、PG-19 576 输出 token，均为 stop |
| T04 | 5 个输出 token，精确匹配原标答 |
| T06 | 工具调用及结果回灌成功 |
| T07 | 2 个会话走完，6/6 轮有效，单轮最多 506 输出 token |

- **0 / PASS**：选中项达到冒烟判据。**1 / ERROR**：预检或执行错误，停止后续派发。**2**：命令参数错误。**3 / REVIEW**：有答案不符或未走完会话等需要复核的结果；工具未通过时 Agent 记 SKIP。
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
