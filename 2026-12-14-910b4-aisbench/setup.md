# 测试服务配置

[返回测试指南](README.md)

## 启动 910B4 参考服务

已有专用服务时可跳过启动步骤。测试镜像只负责发起请求，模型权重与 vLLM Ascend 由服务管理员准备。

在已分配单张 910B4 的环境中，确认调度分配和 `npu-smi info` 显示的实际占用。将下方 `MODEL_DIR` 改为模型权重目录，在单独的终端启动服务。

```bash
export MODEL_DIR=/path/to/weights
vllm serve "$MODEL_DIR" --served-model-name Qwen2.5-0.5B-Instruct \
  --host 127.0.0.1 --port 8000 --tensor-parallel-size 1 \
  --max-model-len 32768 --gpu-memory-utilization 0.75 --enforce-eager --enable-prefix-caching \
  --enable-auto-tool-choice --tool-call-parser hermes
```

保持该终端运行。服务就绪后，在同一台机器的另一个终端按[测试指南](README.md)运行测试。测试结束后，如果服务由你临时启动，可在启动终端按 Ctrl+C 停止。

## 使用其他模型或端口

使用专用测试实例，测试期间只接收本次测试流量。服务需支持流式回答、工具调用和 `structured_outputs.regex` 结构化输出，按模型模板选择工具解析器。默认配置使用 32768 token 上下文窗口。

使用 [bench.sh](README.md#快速开始) 时，在 `config.yaml` 中填写服务地址、模型 ID、分词器目录和鉴权信息，运行 `bash bench.sh run` 即可。下面的 Bash 变量仅供直接使用 Docker 时参考。

直接使用 Docker 命令时，测试容器通过本机回环地址访问服务，同一端口需提供 `/v1/models`、`/v1/chat/completions` 和 `/metrics`。精度和性能测试会读取带 `finished_reason` 标签的 `vllm:request_success_total` 计数器。远端服务请使用已授权的本地转发，保留生产服务的访问控制。

### 在同一个地方配置测试参数

在[运行测试](README.md#运行测试)的代码块顶部填写以下变量，然后执行该代码块。运行单项和连续测试时沿用同一终端。

| 变量 | 填写内容 |
|---|---|
| `MODEL` | `/v1/models` 返回的模型 ID，须完全一致 |
| `PORT` | 测试机上的服务端口或本地转发端口 |
| `TOKENIZER_DIR` | 填写对应分词器目录的绝对路径，目录应包含 `tokenizer.json`、词表和模板。测试容器以只读方式挂载该目录 |

### 连接 950DT 上的服务

使用已部署的专用 vLLM 服务。客户端可运行在同一台 Linux ARM64 主机，也可在其他 Linux ARM64 主机上通过已授权的本地转发访问服务。先确认模型 ID 和指标可读。若端口不同，将下面的 8000 换成本地端口。

```bash
curl -fsS http://127.0.0.1:8000/v1/models
curl -fsS http://127.0.0.1:8000/metrics | grep '^vllm:request_success_total{'
```

确认计数器的 `model_name` 与模型 ID 一致。按实际模型填写上述参数，再运行七项测试。`check` 只做连接和配置检查，工具调用与结构化输出能力由实际用例验证。950DT 尚未完成实机验收，910B4 的启动参数和性能数据仅供参考。
