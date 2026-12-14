# 测试服务配置

[返回测试指南](README.md)

## 启动默认模型服务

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

测试容器通过本机回环地址访问服务，同一端口需提供 `/v1/models`、`/v1/chat/completions` 和 `/metrics`。精度和性能测试会读取带 `finished_reason` 标签的 `vllm:request_success_total` 计数器。远端服务请使用已授权的本地转发，保留生产服务的访问控制。

先按[测试指南](README.md)第 1 步准备镜像。将下面三项改成服务返回的模型 ID、本机端口和对应分词器目录的绝对路径。目录需包含 `tokenizer.json` 及配套词表和模板。

```bash
export MODEL='your-served-model-id'
export PORT=8000
export TOKENIZER_DIR=/absolute/path/to/tokenizer

mkdir -p "$PWD/out" &&
docker run --rm --network host -e MODEL -e PORT \
  --mount "type=bind,src=$TOKENIZER_DIR,dst=/tokenizer,readonly" \
  910b4-aisbench:20261214-v4 check &&
docker run --rm --network host -e MODEL -e PORT \
  --mount "type=bind,src=$TOKENIZER_DIR,dst=/tokenizer,readonly" \
  -v "$PWD/out:/out" 910b4-aisbench:20261214-v4 smoke
echo "退出码=$?"
```

单测时保留上述参数，将最后的 `smoke` 改为[测试指南](README.md)中对应的命令名，例如 `sharegpt`。只更改默认模型的端口时，保留实际模型 ID，去掉两行 `--mount` 即可使用内置分词器。
