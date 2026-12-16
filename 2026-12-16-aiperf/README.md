# AIPerf 0.15.0 双架构 离线测试

使用同一个 Linux AMD64 或 ARM64 镜像测试 OpenAI 兼容的 vLLM 服务。镜像内有 AIPerf 0.15.0、数据集、场景脚本和评分器。测试机需有 Bash、Docker 和模型对应的分词器，无需安装 Python。模型服务由用户[单独启动](setup.md)。

## 快速开始

准备好[离线镜像](#获取镜像)，在可写目录放入 [bench.sh](bench.sh)。联网时可下载脚本。

```bash
curl -fsSLo bench.sh https://raw.githubusercontent.com/weetime/runbooks/main/2026-12-16-aiperf/bench.sh
```

**第一步，初始化。**

```bash
bash bench.sh init
```

脚本在当前目录生成 `config.yaml`。先核对 `base_url`、`model`、`tokenizer_dir` 和鉴权。已有文件会保留。没有配置就执行 `run` 也会自动生成模板并退出。

**第二步，运行。**

```bash
bash bench.sh run
```

先检查 Docker、镜像、数据集、分词器和模型连接。通过后自动按顺序发起测试。每轮进度、运行时间和结果路径会打印到终端。仅预检可运行 `bash bench.sh run --check`，不会发起推理。

## 如何选择场景

在 [config.yaml 示例](config.example.yaml) 中修改 `profile` 和 `cases`，再执行相同的 `run` 命令。

| profile | cases | 执行内容 |
|---|---|---|
| `quick` | `all` | 默认快速验收，Q01 至 Q06 |
| `quick` | `[Q03, Q05]` | 对话和长文摘要 |
| `standard` | `[S01, S07, S11]` | 短问快答、ShareGPT 和 Agent |
| `standard` | `all` | 全部 18 项增强测试 |
| `all` | `all` | 先做 6 项快速测试，再做 18 项增强测试 |

**完整测试**请在专用实例上将下列字段更新到已有配置中，保留模型、地址、鉴权和分词器设置，执行 `bash bench.sh run`。部分场景使用固定样本数，见下表。先确认模型窗口和服务能力，跳过的档位不能计入通过。

```yaml
profile: all
cases: all
samples: 128
max_concurrency: 80
chat_mode: brief
```

**首次试跑增强测试**建议先在专用服务上用以下配置。把服务地址和分词器路径改成实际值。确认结果后再加大样本和并发。

```yaml
profile: standard
cases: [S01, S07, S16, S17]
samples: 2
max_concurrency: 1
max_context: 0
base_url: "http://127.0.0.1:8000/v1"
model: "Qwen2.5-0.5B-Instruct"
tokenizer_dir: "/data/share/models/ModelScope/Qwen2.5-0.5B-Instruct"
api_key_file: ""
repeat: 1
out: "./out"
```

| 参数 | 填写说明 |
|---|---|
| `base_url`、`model` | 服务地址末尾的 `/v1` 可省略。模型 ID 须与 `/v1/models` 一致。远端建议使用 HTTPS |
| `tokenizer_dir` | Q01、Q02 和增强测试需要。填写测试机上包含 `tokenizer.json`、词表和对话模板的目录。容器只读挂载整个目录，不复制权重 |
| `api_key_file`、`api_key` | 无鉴权时均留空。需要 Bearer 鉴权时，推荐填权限受限的单行密钥文件路径，也可在私有配置中填写 `api_key`。二选一，勿提交密钥 |
| `samples` | 每个增强档位的样本上限，1 至 128。正式档默认 128。短样本只用于流程检查，实际并发不会超过样本数 |
| `max_concurrency` | 1 至 80，默认 80。按用例的并发档位限制扫描范围。正式档可能占满模型服务，请使用专用实例 |
| `max_context` | 0 表示使用模型返回的 `max_model_len`。若服务未返回，请填写部署时的实际窗口。两者都提供时取较小值 |
| `chat_mode` | S07、S13 默认 `brief`，在原始对话后追加三句简答要求。设为 `raw` 可按原文回归。两种模式分开比较，生成触顶按错误记录 |
| `rates` | S13 的三档到达速率，默认 `[0.5, 1, 2]` 请求/秒 |
| `repeat`、`out` | 1 至 100 轮，默认一轮。输出根目录默认 `./out`，也可以传 `--out /data/results` |

只使用可信配置。相对路径以执行命令的目录为准。建议使用 Q、S 编号。AIPerf 和 AISBench 使用各自的脚本、配置和结果目录。不要将旧版脚本与新版镜像混用。

## 镜像内的数据集

| 来源 | 镜像内用于测试的数据 |
|---|---|
| GSM8K | 测试集 1,319 道，快速取前 8 道，增强最多 128 道 |
| ShareGPT、LongBench HotpotQA | 各 128 条固定样本 |
| PG-19 | 128 条长文输入，用于摘要、拼接、插码和混合请求 |
| 公开编码轨迹 | 16 个会话，每个回放 3 轮 |
| BFCL V3、C-Eval | 48 条工具调用样本、15 个学科共 128 道验证题 |
| Synthetic | 由镜像中的程序按分词器构造指定长度 |

以上为测试所需数据，子集分数仅适用于该子集。无需挂载数据集。分词器目录须与被测模型匹配。

## 测试用例

Q01、Q02 和除 S11 外的增强档调用原生 `aiperf profile`。Q03–Q06 由镜像内的业务脚本检查对话格式、答案和工具回传。S11 由镜像内的多轮回放器执行，不会运行模型输出的命令。真实任务评分与性能结果分别报告。

[下载完整测试矩阵 CSV](matrix.csv) · [查看计量与验收方法](plan.md)

| 编号 | 场景 | 数据集 | 规格 | 并发 | 每档规模 |
|---|---|---|---|---|---|
| Q01 | 数学精度 | GSM8K | 自然生成 | 1 | 8 |
| Q02 | 基础性能 | GSM8K | 自然生成 | 1 | 8 |
| Q03 | 对话 | ShareGPT | 自然生成 | 1 | 1 |
| Q04 | 文档问答 | LongBench HotpotQA | 自然生成 | 1 | 1 |
| Q05 | 长文摘要 | PG-19 | 开篇摘要 | 1 | 1 |
| Q06 | 工具调用 | 内置查询工具 | 工具请求与回传 | 1 | 1组 |
| S01 | 短问快答 | Synthetic | 1K/256 | 1·8 | 128 |
| S02 | 标准吞吐 | Synthetic | 8K/512 | 1·8·16·32 | 128 |
| S03 | 长提示 | Synthetic | 32K/1024 | 1·8 | 128 |
| S04 | 长输出 | Synthetic | 8K/2048 | 1·8 | 128 |
| S05 | 大文档容量 | Synthetic | 64K 和 128K /1024 | 1·8 | 128 |
| S06 | 并发阶梯 | Synthetic | 8K/512 | 1·8·16·32·48·64·80 | 128 |
| S07 | 真实对话 | ShareGPT | 简答或原文/≤1024 | 1·4·8·16 | 128 |
| S08 | 知识库问答 | LongBench HotpotQA | 原文/≤1024 | 1·8 | 128 |
| S09 | 真实长文 | LongBench + PG-19 拼接 | 约 32K·64K·128K /≤1024 | 1·4·8（32K 加 16） | 128 |
| S10 | 长文定位 | PG-19 插码 | 约 32K·64K·128K·512K·1M | 1 | 每长度 8 位置 |
| S11 | Agent 回放 | 公开编码轨迹 | 每会话 3 轮 | 1·8 | 16 会话 |
| S12 | 工具选择 | BFCL V3 子集 | 单工具·多候选·并行 | 1 | 每类 16 |
| S13 | 泊松到达 | ShareGPT | 默认 0.5·1·2 请求每秒 | 配置上限 | 128 |
| S14 | 前缀复用 | 共享文档 | 首发与后续 | 1 | 首发 1 + 后续 127 |
| S15 | 混合请求 | ShareGPT + PG-19 | 每 8 条简答插入 1 条长文 | 不超过 8 | 128 + 16 |
| S16 | 数学精度 | GSM8K test | 零样本 | 1 | 128 |
| S17 | 中文知识 | C-Eval 验证集 | 15 个学科混合 | 1 | 128 |
| S18 | 推测解码 | Synthetic | 8K/512 | 1 | 128 |

## 结果保存位置

脚本每次生成 `out/日期-时间-随机串/`，终端末尾会打印绝对路径。预检目录带 `check-` 前缀。

| 文件 | 内容 |
|---|---|
| `plan.json` | 模型、地址、场景、窗口和限制参数 |
| `verify.log`、`console.log` | 镜像校验及带时间的进度日志 |
| `rounds.json` | 计划轮数和实际返回码 |
| `summary.json` | 单轮结果。多轮分别位于 `round-001/` 等子目录 |
| `Sxx/档位/artifacts/` | AIPerf 原生报告 `profile_export_aiperf.json`、CSV、逐请求记录 `profile_export.jsonl`。Q01 和 Q02 位于 `accuracy/S16/S16-C1/` 和 `performance/S16/S16-C1/` 下 |
| `Sxx/档位/` | 请求明细、档位结果或 Agent 回放记录。跳过的原因见本轮汇总 |

执行进度达到 100% 表示所选项目都已处理。**只有全部计划轮次完成、退出码均为 0 且所选项全部 PASS 才算通过。** 退出码 3 表示有待复核或跳过项。出现 ERROR 时查看 `detail` 和具体档位的 `reason`，执行错误会停止后续轮次。评分流程通过不代表全部答对。

## 获取镜像

在已登录 SWR 的测试机上执行。相同标签按主机选择 Linux AMD64 或 ARM64。镜像只需要 CPU，模型服务需要另行部署。

```bash
IMAGE=swr.cn-north-4.myhuaweicloud.com/runner/ascend-aiperf:0.15.0-r3
docker pull "$IMAGE" &&
docker tag "$IMAGE" ascend-aiperf:0.15.0-r3 &&
docker run --rm --network none ascend-aiperf:0.15.0-r3 verify
```

双架构索引的 SHA-256 为 `d08abc219afbc977c1da57fcb6a41572e15ccacd350e1e0f24b6285b50a5f1dd`。

离线环境请将对应架构的压缩包和同名 `.sha256` 文件放在一起。每台主机只导入一个架构。

```bash
case "$(uname -m)" in
  x86_64) ARCH=amd64 ;;
  aarch64|arm64) ARCH=arm64 ;;
  *) ARCH=unsupported ;;
esac
FILE=ascend-aiperf-0.15.0-r3-linux-$ARCH.tar.gz
sha256sum -c "$FILE.sha256" &&
docker load -i "$FILE" &&
docker run --rm --network none ascend-aiperf:0.15.0-r3 verify
```

临时转发容器使用宿主机网络和标准输入接收密钥，压测容器使用隔离网络。请在同一台 Linux 主机上执行脚本和 Docker 守护进程。数据和评分器随镜像交付，测试不需要在线下载数据集。
