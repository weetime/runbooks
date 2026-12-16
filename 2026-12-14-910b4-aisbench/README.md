# 昇腾模型服务测试指南

用 [bench.sh](bench.sh) 串行运行 7 项基础测试，支持多选和重复运行。AISBench 与数据集已包含在同一个 ARM64 镜像中。宿主机无需安装 Python。

## 交互式编排

在 Linux ARM64 测试机上打开 Bash，确认能运行 Docker、当前目录可写、模型服务可访问。首次使用请先[获取镜像](#获取镜像)并确认[服务配置](setup.md)。

**下载脚本**。已在本指南目录中或已离线复制 `bench.sh` 时跳过此步。

```bash
curl -fsSLo bench.sh https://raw.githubusercontent.com/weetime/runbooks/main/2026-12-14-910b4-aisbench/bench.sh
```

**启动菜单**。下面的命令使用本地镜像，将结果保存到当前目录的 `out/` 下。

```bash
bash bench.sh --image ascend-aisbench:20261214-v4 --out ./out
```

已登录 SWR 且有拉取权限时，可直接运行 `bash bench.sh`。脚本默认使用完整的 SWR 镜像名。

| 依次填写 | 示例和说明 |
|---|---|
| 场景 | 回车选全部，或输入 `3,5,7`。见[编号和通过条件](#测试用例) |
| 服务地址 | 例如 `http://127.0.0.1:8000/v1`，末尾的 `/v1` 可省。远端建议使用 HTTPS。地址中不要填写密钥 |
| 模型 ID | 填 `/v1/models` 返回的 `id`，默认 `Qwen2.5-0.5B-Instruct` |
| 分词器 | 选了 2 才询问。默认模型可回车用内置分词器，其他模型填写本机目录，如 `/data/models/Qwen3-4B` |
| 轮数 | 默认 1，可填 1 到 100 |
| 确认 | 核对顺序、模型、地址和挂载路径后输入 `y`，直接回车取消 |
| API Key | 隐藏输入，无鉴权直接回车。由转发容器添加 Bearer 认证，密钥无需写入命令或配置文件 |

例如选 `3,5,7` 会按 ShareGPT → PG-19 → 工具调用 → Agent 执行。工具调用是 Agent 的前置检查，每轮只执行一次，未通过时跳过 Agent。

**分词器路径**可以是本地模型目录或单独的分词器目录，需包含匹配的 `tokenizer.json` 及相关词表和模板。脚本将整个目录只读挂载到容器的 `/tokenizer`，不会复制权重。远端推理时也填写测试主机上的路径。精度和性能测试还需要服务提供同一地址前缀下的 `/metrics`，测试期间请使用独占实例。交互模式的性能指标包含本机请求转发开销。

## 结果保存位置

默认写入**启动命令时所在目录**的 `./out/`。每次运行会在下面创建独立的 `日期-时间-随机串/` 子目录，终端会打印其绝对路径。容器中的 `/out` 映射到该子目录，容器退出后结果保留在测试机上。

如需集中存储，用下面的命令替代上面的启动命令。将 `/data/aisbench/results` 换成有写权限的路径。

```bash
bash bench.sh --image ascend-aisbench:20261214-v4 --out /data/aisbench/results
```

运行结束后，复制终端打印的「结果目录」完整路径，按提示粘贴即可查看汇总。

```bash
read -r -p '粘贴本次结果目录并回车 ' RESULT_DIR
cat "$RESULT_DIR/rounds.json"
for report in "$RESULT_DIR/summary.json" "$RESULT_DIR"/round-*/summary.json; do
  if [[ -f "$report" ]]; then
    echo "$report"
    cat "$report"
    echo
  fi
done
```

| 文件 | 用途 |
|---|---|
| `plan.json` | 所选场景、地址、模型、镜像和轮数 |
| `verify.log`、`console.log` | 镜像校验、预检及测试日志 |
| `rounds.json` | 请求轮数与各轮退出码 |
| `summary.json` | 单轮各项状态、指标和检查结果 |
| `round-001/summary.json` 等 | 多轮时每轮一份汇总 |

**通过条件**为所有计划轮次都完成、每轮退出码均为 0、每项均为 `PASS`。例如执行两轮，`exit_codes` 应为 `[0, 0]`。退出码 3 表示需要复核。若预检失败，可能还没有汇总文件，请查看终端输出和日志。

## 测试用例

| 编号 | 场景 | 测试内容 | 通过条件 |
|---|---|---|---|
| 1 | `accuracy` | GSM8K 数学题 8 道 | 8 道题均完成评分，正确率单独报告 |
| 2 | `performance` | 依次发送 8 道 GSM8K 题，流式生成 | 8 次请求成功，输出 token 数与汇总一致 |
| 3 | `sharegpt` | 1 条 ShareGPT 消息，聚焦前两条记录 | 单段 4 句英文，未触发重复或列举检查 |
| 4 | `rag` | 1 条带上下文的 LongBench 问答 | 去掉首尾空白后与任一参考答案一致 |
| 5 | `pg19` | 1 段 PG-19 长文，聚焦开篇场景 | 单段 3 句英文，未触发重复检查 |
| 6 | `tool` | 调用查询工具并返回结果 | 调用和参数正确，最终回答含工具返回值 |
| 7 | `agent` | 先检查工具调用，再回放 2 个编码会话 | 两个会话各完成 3 轮，合计 6/6 轮有效 |

输出达到上限即判失败。Agent 只回放已记录的观察结果，不执行模型生成的命令。

[扩展测试矩阵](plan.md)中的专项压测需另行安排。

## 查看结果和指标

| 看到的状态 | 如何判断 |
|---|---|
| `PASS` | 该项达到表中的通过条件 |
| `REVIEW` | 需要复核，查看对应场景的回答和检查结果 |
| `ERROR` | 执行出错，查看该项的 `detail` 和日志 |
| `SKIP` | 前置检查未通过，本项没有执行 |

以下是一台 910B4 单卡使用默认模型执行交互式编排的**单轮实测示例**。数值用于说明字段含义，不作为其他模型的达标线。

| `summary.json` 字段 | 实测值 | 含义 |
|---|---:|---|
| `accuracy.accuracy_percent` | 50% | 数学题答对 4/8，评分流程仍可通过 |
| `performance.ttft` | 92.4 ms | 发出请求到收到首个 token 的平均时间 |
| `performance.tpot` | 37.5 ms | 首个 token 之后，平均生成一个 token 的时间 |
| `performance.output_throughput` | 26.51 token/s | 测试期间每秒生成的输出 token 数 |
| `agent.valid` | 6 | 6 轮会话全部有效 |

要复核回答，打开 `sharegpt.json`、`rag.json`、`pg19.json` 或 `gate/turns.jsonl`。对话和摘要的 `format` 记录目标句数、实际句数和检查结果。格式通过后仍需对照原文确认事实。长文实际输入长度见 `pg19.usage.prompt_tokens`。

## 测试环境

| 准备项 | 本指南使用的配置 |
|---|---|
| 测试终端 | Linux ARM64、Bash、Docker，当前目录可写 |
| 模型服务 | 单张 910B4，vLLM Ascend，`Qwen2.5-0.5B-Instruct`，上下文窗口 32768 token |
| 连接方式 | 示例为本机 `127.0.0.1:8000`，也可填写远端地址，使用专用实例，测试期间不接入其他请求 |
| 服务能力 | 流式回答、工具调用、结构化输出 `structured_outputs.regex` 和 `/metrics` |

**适用范围**　910B4 已完成双机验证。950DT 可按相同接口要求接入，尚未完成实机验收。测试客户端不直接使用 NPU。

还没有模型服务，或要换模型、端口？先看[服务配置](setup.md)。测试镜像只负责发送请求，模型服务需单独启动。

脚本先校验镜像内的文件，再用同一个镜像启动两个临时容器。转发容器使用宿主机网络，通过标准输入接收密钥。测试容器关闭外部网络，通过私有 Unix 套接字发送请求。测试结束后脚本清理临时容器。

## 获取镜像

本机已有 `ascend-aisbench:20261214-v4` 时可跳过。按现有条件选择以下一种方式。

**复用原有 910B4 镜像**（本机已有旧名称的 v4 时无需下载。旧离线包请先按原文件名校验并导入。）

```bash
docker tag 910b4-aisbench:20261214-v4 ascend-aisbench:20261214-v4
```

**从镜像仓库拉取**（已登录 SWR 且有读取权限）

```bash
docker pull swr.cn-north-4.myhuaweicloud.com/runner/ascend-aisbench:20261214-v4 &&
docker tag swr.cn-north-4.myhuaweicloud.com/runner/ascend-aisbench:20261214-v4 ascend-aisbench:20261214-v4
```

**从离线包导入**（在压缩包和校验文件所在目录执行）

```bash
sha256sum -c ascend-aisbench-20261214-v4.tar.gz.sha256 &&
docker load -i ascend-aisbench-20261214-v4.tar.gz
```

## 运行测试

以下为可选的 Docker 直连方式，适用于本机无鉴权服务。已经通过菜单完成测试的用户无需重复执行。

在希望保存结果的目录打开 Bash。**默认环境直接复制下面整段运行**。使用其他模型时只需先改开头的 `MODEL`、`PORT` 和 `TOKENIZER_DIR`。同一终端的单项和连续测试共用这组配置。输出目录固定为配置时所在目录的 `out/`。

```bash
IMAGE=ascend-aisbench:20261214-v4
MODEL=Qwen2.5-0.5B-Instruct
PORT=8000
TOKENIZER_DIR=""

BENCH_ARGS=(--network host -e "MODEL=$MODEL" -e "PORT=$PORT" -v "$PWD/out:/out")
if [[ -n "$TOKENIZER_DIR" ]]; then
  BENCH_ARGS+=(--mount "type=bind,src=$TOKENIZER_DIR,dst=/tokenizer,readonly")
fi

(
  rc=0
  mkdir -p "$PWD/out" &&
  docker run --rm --network none "$IMAGE" verify &&
  docker run --rm "${BENCH_ARGS[@]}" "$IMAGE" check &&
  docker run --rm "${BENCH_ARGS[@]}" "$IMAGE" smoke || rc=$?
  printf '退出码=%s\n' "$rc"
  exit "$rc"
)
```

`verify` 校验镜像内的文件，`check` 核对模型 ID、分词器文件和服务指标。两项通过后，`smoke` 才会开始发送推理请求。**退出码为 0 且 7 项均为 `PASS`，本轮基础测试通过。** [查看结果和指标](#查看结果和指标)

## 单独测试一个场景

如果只想测一项，在上方代码块中先执行从 `IMAGE=` 到 `fi` 的配置部分，再选一行运行。已经运行过整套测试时，在同一终端直接选一行即可。

```bash
docker run --rm "${BENCH_ARGS[@]}" "$IMAGE" accuracy
docker run --rm "${BENCH_ARGS[@]}" "$IMAGE" performance
docker run --rm "${BENCH_ARGS[@]}" "$IMAGE" sharegpt
docker run --rm "${BENCH_ARGS[@]}" "$IMAGE" rag
docker run --rm "${BENCH_ARGS[@]}" "$IMAGE" pg19
docker run --rm "${BENCH_ARGS[@]}" "$IMAGE" tool
docker run --rm "${BENCH_ARGS[@]}" "$IMAGE" agent
```

## 连续测试三轮

沿用[运行测试](#运行测试)中的配置，在同一终端执行。默认模型单卡实测约 13 分钟。

```bash
docker run --rm "${BENCH_ARGS[@]}" -e REPEAT=3 "$IMAGE" smoke
```

打开本次运行目录的 `rounds.json`，确认 `exit_codes` 为 `[0, 0, 0]`。每轮结果分别保存在 `round-001/`、`round-002/` 和 `round-003/`。
