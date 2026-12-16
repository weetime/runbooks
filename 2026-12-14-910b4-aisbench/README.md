# 昇腾模型服务测试指南

用 [bench.sh](bench.sh) 串行运行 7 项基础测试，支持多选和重复运行。AISBench 与数据集已包含在同一个 ARM64 镜像中。宿主机无需安装 Python。

## 快速开始

在 Linux ARM64 测试机上准备 Bash、Docker、[v4 镜像](#获取镜像)和[已启动的模型服务](setup.md)。选择可写目录，放入 [bench.sh](bench.sh)。离线时只需复制这个脚本，联网时可用以下命令下载。

```bash
curl -fsSLo bench.sh https://raw.githubusercontent.com/weetime/runbooks/main/2026-12-14-910b4-aisbench/bench.sh
```

**第一步，生成配置。**

```bash
bash bench.sh init
```

打开当前目录的 `config.yaml`，核对服务地址、模型 ID、鉴权和分词器路径。已有配置会保留。首次直接执行 `run` 也会生成配置并退出，确认参数后再运行即可。

**第二步，执行测试。**

```bash
bash bench.sh run
```

脚本会读取当前目录的 `config.yaml`，自动预检，通过后按顺序执行全套或所选用例，全程无需按键。每次启动都会打印[结果目录](#结果保存位置)。换模型或选场景时，修改配置再运行同一条命令。

## 配置说明

[查看完整示例](config.example.yaml)。以下示例使用可从测试机访问的本地服务。只运行可信目录中的配置，相对路径以执行命令时所在目录为准。

```yaml
# 按服务实际值修改。cases 可用 all 或编号列表，如 [3, 5, 7]。
cases: all
base_url: "http://127.0.0.1:8000/v1"
model: "Qwen2.5-0.5B-Instruct"
# 性能测试需要测试机上含 tokenizer.json 的目录，其他模型请换成对应路径。
tokenizer_dir: "/data/share/models/ModelScope/Qwen2.5-0.5B-Instruct"
repeat: 1
out: "./out"
# 无鉴权保持空字符串。有鉴权建议填单行密钥文件的绝对路径。
api_key_file: ""
api_key: ""
```

| 要修改的内容 | 填写方法 |
|---|---|
| 测试场景 | `cases: all` 跑全部。改成 `cases: [3, 5, 7]` 会依次运行 ShareGPT、PG-19、工具调用和 Agent。脚本会去重并自动补齐 Agent 的工具检查。[查看编号和通过条件](#测试用例) |
| 模型服务 | `base_url` 可带或省略末尾的 `/v1`。`127.0.0.1` 指测试机本身，远端服务请填实际地址并优先使用 HTTPS。`model` 必须与 `/v1/models` 返回的 ID 一致 |
| 分词器 | 选性能测试（2 或 all）必须填 `tokenizer_dir`。填写**测试机上**包含匹配的 `tokenizer.json`、词表和模板的目录。即使模型服务在远端，也要在测试机准备该目录。脚本只读挂载到 `/tokenizer`，不会复制权重 |
| 鉴权 | 无鉴权时两项都留空。需要 Bearer 认证时，推荐把 `api_key_file` 设为权限受限的单行密钥文件路径。也可在本机私有配置中填写 `api_key`，两项只填一种。不要把密钥提交到仓库 |
| 轮数和输出 | `repeat` 为 1 至 100 的整数。`out` 为结果根目录，默认 `./out` |

**预检范围**包括 Docker、配置字段、输出目录、镜像文件、AISBench、所选数据集、服务连接、鉴权与模型 ID。性能测试会读取挂载的分词器，精度和性能测试还会检查同一服务前缀下的 `/metrics` 计数器。请使用专用实例，避免其他流量影响计数。工具调用和输出质量由实际用例判定。

只想预检时用 `bash bench.sh run --check`，日志写入 `check-` 开头的目录，不发送推理请求。若提示连接被拒绝，先确认模型服务正在运行，核对 `base_url` 的主机和端口。脚本优先使用本地 `ascend-aisbench:20261214-v4`，缺少时使用 SWR 完整镜像名。

## 交互式编排

临时改用菜单时执行 `bash bench.sh run --interactive`。此模式忽略配置文件，按提示填写参数。输入 `y` 确认后再输入 API Key，无鉴权时直接回车。

## 结果保存位置

终端和 `console.log` 按测试机本地时间记录轮次、用例序号、状态和耗时（分:秒）。单项运行超过 10 秒时，每 10 秒更新一次。精度和性能显示已收到的响应数（含预热），Agent 显示已记录轮数。总进度按所有轮次的用例数计算，包含待复核、失败和跳过的项目。是否通过以执行汇总和退出码为准。

默认写入**启动命令时所在目录**的 `./out/`。每次运行会在下面创建独立的 `日期-时间-随机串/` 子目录，终端会打印其绝对路径。容器中的 `/out` 映射到该子目录，容器退出后结果保留在测试机上。

如需集中存储，用下面的命令替代上面的启动命令。将 `/data/aisbench/results` 换成有写权限的路径。

```bash
bash bench.sh run --out /data/aisbench/results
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

脚本使用同一镜像读取 YAML、校验镜像内的文件，再用同一个镜像启动两个临时容器。转发容器使用宿主机网络，通过标准输入接收密钥。测试容器关闭外部网络，通过私有 Unix 套接字发送请求。测试结束后脚本清理临时容器。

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
TOKENIZER_DIR="/data/share/models/ModelScope/Qwen2.5-0.5B-Instruct"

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
