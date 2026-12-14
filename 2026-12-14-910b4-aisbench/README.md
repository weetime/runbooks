# 910B4 模型服务测试指南

用一个 Docker 镜像即可完成 7 项基础测试。镜像已包含 AISBench 和测试数据，无需下载脚本或数据集。

以下命令在 **Linux ARM64 测试机**上执行，需要 Docker 和本机的专用模型服务。服务需支持 vLLM 的 `structured_outputs.regex`。默认模型为 `Qwen2.5-0.5B-Instruct`，端口为 `8000`。如果还没有服务或要测试其他模型，请先看[服务配置](setup.md)。

## 1. 准备镜像

已导入 `910b4-aisbench:20261214-v4` 的用户可直接进入第 2 步。首次使用时，按交付方式任选一种。

**从镜像仓库拉取**（已登录 SWR 且有读取权限）

```bash
docker pull swr.cn-north-4.myhuaweicloud.com/runner/910b4-aisbench:20261214-v4 &&
docker tag swr.cn-north-4.myhuaweicloud.com/runner/910b4-aisbench:20261214-v4 910b4-aisbench:20261214-v4
```

**从离线包导入**（在压缩包和校验文件所在目录执行）

```bash
sha256sum -c 910b4-aisbench-20261214-v4.tar.gz.sha256 &&
docker load -i 910b4-aisbench-20261214-v4.tar.gz
```

## 2. 运行全部 7 项

在希望保存结果的目录执行以下命令。前两项检查通过后会自动开始测试。只想测一个场景时，可以直接使用下方的单项命令。

```bash
mkdir -p "$PWD/out" &&
docker run --rm --network none 910b4-aisbench:20261214-v4 verify &&
docker run --rm --network host 910b4-aisbench:20261214-v4 check &&
docker run --rm --network host -v "$PWD/out:/out" 910b4-aisbench:20261214-v4 smoke
echo "退出码=$?"
```

## 3. 查看结果

**退出码为 0 且 7 项均显示 `PASS`，本次基础测试通过。** 如果出现 `ERROR`、`REVIEW` 或 `SKIP`，本次未全部通过。输出达到上限也算失败。

终端的 `Results: /out/<运行编号>` 对应当前目录下的 `out/<运行编号>/`。每次运行都会新建目录，保留之前的结果。

| 想看什么 | 打开哪个文件 |
|---|---|
| 各项是否通过、数学正确率和性能数据 | `summary.json` |
| 对话、文档问答和长文摘要的原始回答 | `sharegpt.json`、`rag.json`、`pg19.json` |
| Agent 每一轮的请求和回答 | `gate/turns.jsonl` |

数学测试的 `PASS` 表示 8 道题都完成评分，实际正确率看 `accuracy_percent`。v4 使用服务端结构化输出约束句数，并在客户端检查完整回答。打开 `summary.json` 查看 `format` 下的目标句数、实际句数和检查结果。句数不符、列表或重复句式命中规则时不能通过。事实是否符合原文还需阅读回答确认。

## 按需运行单项

在同一台测试机上选择一条命令执行，结果同样保存到当前目录的 `out/` 下。

**数学精度**　用 GSM8K 的 8 道题计算答对比例

```bash
docker run --rm --network host -v "$PWD/out:/out" 910b4-aisbench:20261214-v4 accuracy
```

**生成性能**　依次发送 8 道 GSM8K 题，测首字延迟、每个后续 token 的生成时间和吞吐量

```bash
docker run --rm --network host -v "$PWD/out:/out" 910b4-aisbench:20261214-v4 performance
```

**自然对话**　保留 1 条 ShareGPT 原始消息，要求根据前两条记录写一段 4 句英文短文。

```bash
docker run --rm --network host -v "$PWD/out:/out" 910b4-aisbench:20261214-v4 sharegpt
```

**文档问答**　用 1 条 LongBench 样本检查回答是否与参考答案一致

```bash
docker run --rm --network host -v "$PWD/out:/out" 910b4-aisbench:20261214-v4 rag
```

**长文摘要**　读取 PG-19 长文，根据开篇场景生成一段 3 句英文摘要。实际输入长度见 `prompt_tokens`。

```bash
docker run --rm --network host -v "$PWD/out:/out" 910b4-aisbench:20261214-v4 pg19
```

**工具调用**　检查模型能否调用查询工具，并用返回值回答问题

```bash
docker run --rm --network host -v "$PWD/out:/out" 910b4-aisbench:20261214-v4 tool
```

**多轮会话**　先验证工具调用，再回放 2 个编码会话，每个 3 轮。只返回录制好的观察结果，不执行模型生成的命令

```bash
docker run --rm --network host -v "$PWD/out:/out" 910b4-aisbench:20261214-v4 agent
```

## 连续运行 3 轮

```bash
docker run --rm --network host -e REPEAT=3 -v "$PWD/out:/out" 910b4-aisbench:20261214-v4 smoke
```

打开本次结果目录的 `rounds.json`，确认 `exit_codes` 为 `[0, 0, 0]`。每轮明细分别保存在 `round-001/`、`round-002/` 和 `round-003/`。

[扩展测试矩阵（CSV）](matrix.csv) 列出 25 项规划场景。当前 v4 镜像的 `smoke` 命令只执行上面的 7 项。
