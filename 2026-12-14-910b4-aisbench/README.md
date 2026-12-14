# 昇腾模型服务测试指南

用一个 Docker 镜像完成 7 项基础测试。镜像包含 AISBench 和测试数据，无需克隆仓库、下载脚本或安装 Python。

**已有 `ascend-aisbench:20261214-v4` 和模型服务？** 直接跳到[运行测试](#运行测试)。默认模型单卡跑完一轮约 **5 分钟**，不含下载镜像和启动服务。其他模型的耗时会变化。

## 测试环境

| 准备项 | 本指南使用的配置 |
|---|---|
| 测试终端 | Linux ARM64、Bash、Docker，当前目录可写 |
| 模型服务 | 单张 910B4，vLLM Ascend，`Qwen2.5-0.5B-Instruct`，上下文窗口 32768 token |
| 连接方式 | 本机 `127.0.0.1:8000`，使用专用实例，测试期间不接入其他请求 |
| 服务能力 | 流式回答、工具调用、结构化输出 `structured_outputs.regex` 和 `/metrics` |

**适用范围**　910B4 已完成双机验证。950DT 可按相同接口要求接入，尚未完成实机验收。测试客户端不直接使用 NPU。

还没有模型服务，或要换模型、端口？先看[服务配置](setup.md)。测试镜像只负责发送请求，模型服务需单独启动。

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

## 测试用例

| 命令 | 测试内容 | 通过条件 |
|---|---|---|
| `accuracy` | GSM8K 数学题 8 道 | 8 道题均完成评分，正确率单独报告 |
| `performance` | 依次发送 8 道 GSM8K 题，流式生成 | 8 次请求成功，输出 token 数与汇总一致 |
| `sharegpt` | 1 条 ShareGPT 消息，聚焦前两条记录 | 单段 4 句英文，未触发重复或列举检查 |
| `rag` | 1 条带上下文的 LongBench 问答 | 去掉首尾空白后与任一参考答案一致 |
| `pg19` | 1 段 PG-19 长文，聚焦开篇场景 | 单段 3 句英文，未触发重复检查 |
| `tool` | 调用查询工具并返回结果 | 调用和参数正确，最终回答含工具返回值 |
| `agent` | 先检查工具调用，再回放 2 个编码会话 | 两个会话各完成 3 轮，合计 6/6 轮有效 |

输出达到上限即判失败。Agent 只回放已记录的观察结果，不执行模型生成的命令。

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

## 查看结果和指标

终端显示 `Results: /out/<运行编号>` 后，在配置时所在的目录打开 `out/<运行编号>/summary.json`。每次运行都会新建目录。单项测试只列出该项和必要的前置检查。

| 看到的状态 | 如何判断 |
|---|---|
| `PASS` | 该项达到表中的通过条件 |
| `REVIEW` | 需要复核，查看对应场景的回答和检查结果 |
| `ERROR` | 执行出错，查看该项的 `detail` 和日志 |
| `SKIP` | 前置检查未通过，本项没有执行 |

以下是一台 910B4 单卡使用默认模型的**单轮实测示例**。数值用于说明字段含义，不作为其他模型的达标线。

| `summary.json` 字段 | 实测值 | 含义 |
|---|---:|---|
| `accuracy.accuracy_percent` | 50% | 数学题答对 4/8，评分流程仍可通过 |
| `performance.ttft` | 90.4 ms | 发出请求到收到首个 token 的平均时间 |
| `performance.tpot` | 36.2 ms | 首个 token 之后，平均生成一个 token 的时间 |
| `performance.output_throughput` | 27.47 token/s | 测试期间每秒生成的输出 token 数 |
| `agent.valid` | 6 | 6 轮会话全部有效 |

要复核回答，打开 `sharegpt.json`、`rag.json`、`pg19.json` 或 `gate/turns.jsonl`。对话和摘要的 `format` 记录目标句数、实际句数和检查结果。格式通过后仍需对照原文确认事实。长文实际输入长度见 `pg19.usage.prompt_tokens`。

## 连续测试三轮

沿用[运行测试](#运行测试)中的配置，在同一终端执行。默认模型单卡实测约 13 分钟。

```bash
docker run --rm "${BENCH_ARGS[@]}" -e REPEAT=3 "$IMAGE" smoke
```

打开本次运行目录的 `rounds.json`，确认 `exit_codes` 为 `[0, 0, 0]`。每轮结果分别保存在 `round-001/`、`round-002/` 和 `round-003/`。
