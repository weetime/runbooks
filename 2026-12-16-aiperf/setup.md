# 模型服务与分词器

[返回快速开始](README.md#快速开始)

已有可用的专用 vLLM 服务时，可直接配置本地 `config.yaml`。服务需提供 `/v1/models`、`/v1/chat/completions` 和流式用量统计。Q01、Q02 需要 `/metrics`。基础业务验收涉及结构化输出和自动工具选择，请按模型模板选择解析器。

## 在单张 910B4 上启动参考服务

在已分配单张 NPU 且已准备好 vLLM Ascend 的环境中，先核对调度分配和 `npu-smi info`。将下方路径替换为模型权重目录。

```bash
export MODEL_DIR=/data/share/models/ModelScope/Qwen2.5-0.5B-Instruct
vllm serve "$MODEL_DIR" --served-model-name Qwen2.5-0.5B-Instruct \
  --host 127.0.0.1 --port 8000 --tensor-parallel-size 1 \
  --max-model-len 32768 --gpu-memory-utilization 0.75 --enforce-eager \
  --enable-prefix-caching --enable-auto-tool-choice --tool-call-parser hermes
```

保持服务终端运行，在同一台主机的另一个终端执行 `bash bench.sh init`。确认 `tokenizer_dir` 指向上面的实际目录，随后执行 `bash bench.sh run --check`。本示例只监听本机回环地址。服务不会由测试脚本创建或停止。

## 使用远端服务

在测试机准备与服务版本一致的分词器文件和聊天模板，可使用只包含分词器文件的目录。设置服务地址、模型 ID 和本地分词器路径。需要鉴权时用 `api_key_file` 指向权限受限的单行密钥文件。确认地址与证书有效，避免将密钥写入命令、URL 或测试结果。

若出现连接被拒绝，检查模型服务是否已就绪及主机、端口是否正确。测试机上的 `127.0.0.1` 只能访问本机服务或已建立的本地转发端口。

ARM64 客户端也可连接其他硬件的兼容服务。950DT 仍需按具体模型和服务版本单独验收。
