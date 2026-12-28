# DeepSeek-V4.1-Flash-1214 W4A8 · 双机 910B4-1

两台服务器各 8 卡，镜像 `quay.io/ascend/vllm-ascend:v0.35.0rc1`。在已挂载八张卡、昇腾驱动和模型目录 `/model` 的 host 网络容器内执行。两种配方均使用 TP8、EP、MRV2、DSpark 5，仅将 Engram 权重卸载到 CPU。

两台分别设置环境变量。将示例地址和网卡替换为实际值，节点二将 NODE_IP 设为 `192.0.2.20`。

```bash
export NODE_IP=192.0.2.10 NIC=eth0
export VLLM_USE_V2_MODEL_RUNNER=1
export VLLM_ENGINE_READY_TIMEOUT_S=3600
export PYTORCH_NPU_ALLOC_CONF=expandable_segments:True
export HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1 PYTHONUNBUFFERED=1
export ASCEND_RT_VISIBLE_DEVICES=0,1,2,3,4,5,6,7
export VLLM_HOST_IP="${NODE_IP:?}" HCCL_IF_IP="$NODE_IP"
export GLOO_SOCKET_IFNAME="${NIC:?}" TP_SOCKET_IFNAME="$NIC" HCCL_SOCKET_IFNAME="$NIC"
export no_proxy=localhost,127.0.0.1,192.0.2.10,192.0.2.20
if [[ -f /usr/lib/aarch64-linux-gnu/libjemalloc.so.2 ]]; then
  export LD_PRELOAD="/usr/lib/aarch64-linux-gnu/libjemalloc.so.2${LD_PRELOAD:+:$LD_PRELOAD}"
fi
```

## 双副本

两台各执行一次相同命令。每个副本独立提供服务，客户端可分别访问两台的 18661 端口。

```bash
vllm serve /model \
  --host "$NODE_IP" \
  --port 18661 \
  --served-model-name deepseek-v4.1-flash-1214 \
  --trust-remote-code \
  --quantization ascend \
  --data-parallel-size 1 \
  --tensor-parallel-size 8 \
  --enable-expert-parallel \
  --max-model-len 1048576 \
  --max-num-batched-tokens 4096 \
  --max-num-seqs 32 \
  --gpu-memory-utilization 0.90 \
  --block-size 128 \
  --enable-prompt-tokens-details \
  --model-loader-extra-config '{"enable_multithread_load":true,"num_threads":128}' \
  --safetensors-load-strategy lazy \
  --tokenizer-mode deepseek_v41 \
  --reasoning-parser deepseek_v41 \
  --tool-call-parser deepseek_v41 \
  --enable-auto-tool-choice \
  --speculative-config '{"method":"dspark","num_speculative_tokens":5,"enforce_eager":true}' \
  --compilation-config '{"cudagraph_mode":"FULL_DECODE_ONLY"}' \
  --engram-config '{"cpu_offload":true,"dp_shared_memory":false}' \
  --additional-config '{"enable_cpu_binding":true,"ascend_compilation_config":{"enable_npugraph_ex":false,"enable_static_kernel":false}}' \
  --enable-prefix-caching
```

## 1P1D

节点一负责预填充，节点二负责解码。Router 先将请求发给 P 端，再将 KV 传输参数交给 D 端生成回复。两端通过 MooncakeHybridConnector 传输 KV Cache。

### 节点一 · Prefill

```bash
vllm serve /model \
  --host "$NODE_IP" \
  --port 18661 \
  --served-model-name deepseek-v4.1-flash-1214 \
  --trust-remote-code \
  --quantization ascend \
  --data-parallel-size 1 \
  --tensor-parallel-size 8 \
  --enable-expert-parallel \
  --max-model-len 1048576 \
  --max-num-batched-tokens 4096 \
  --max-num-seqs 16 \
  --gpu-memory-utilization 0.90 \
  --block-size 128 \
  --enable-prompt-tokens-details \
  --model-loader-extra-config '{"enable_multithread_load":true,"num_threads":128}' \
  --safetensors-load-strategy lazy \
  --tokenizer-mode deepseek_v41 \
  --reasoning-parser deepseek_v41 \
  --tool-call-parser deepseek_v41 \
  --enable-auto-tool-choice \
  --speculative-config '{"method":"dspark","num_speculative_tokens":5}' \
  --compilation-config '{"cudagraph_mode":"FULL_DECODE_ONLY"}' \
  --engram-config '{"cpu_offload":true,"dp_shared_memory":false}' \
  --additional-config '{"enable_cpu_binding":true,"ascend_compilation_config":{"enable_npugraph_ex":false,"enable_static_kernel":false}}' \
  --enforce-eager \
  --enable-prefix-caching \
  --kv-transfer-config '{"kv_connector":"MooncakeHybridConnector","kv_role":"kv_producer","kv_port":30000,"kv_connector_extra_config":{"prefill":{"dp_size":1,"tp_size":8},"decode":{"dp_size":1,"tp_size":8}},"engine_id":"0"}'
```

### 节点二 · Decode

```bash
vllm serve /model \
  --host "$NODE_IP" \
  --port 18661 \
  --served-model-name deepseek-v4.1-flash-1214 \
  --trust-remote-code \
  --quantization ascend \
  --data-parallel-size 1 \
  --tensor-parallel-size 8 \
  --enable-expert-parallel \
  --max-model-len 1048576 \
  --max-num-batched-tokens 400 \
  --max-num-seqs 32 \
  --gpu-memory-utilization 0.90 \
  --block-size 128 \
  --enable-prompt-tokens-details \
  --model-loader-extra-config '{"enable_multithread_load":true,"num_threads":128}' \
  --safetensors-load-strategy lazy \
  --tokenizer-mode deepseek_v41 \
  --reasoning-parser deepseek_v41 \
  --tool-call-parser deepseek_v41 \
  --enable-auto-tool-choice \
  --speculative-config '{"method":"dspark","num_speculative_tokens":5,"enforce_eager":true}' \
  --compilation-config '{"cudagraph_mode":"FULL_DECODE_ONLY"}' \
  --engram-config '{"cpu_offload":true,"dp_shared_memory":false}' \
  --additional-config '{"enable_cpu_binding":true,"recompute_scheduler_enable":true,"ascend_compilation_config":{"enable_npugraph_ex":false,"enable_static_kernel":false}}' \
  --no-enable-prefix-caching \
  --async-scheduling \
  --kv-transfer-config '{"kv_connector":"MooncakeHybridConnector","kv_role":"kv_consumer","kv_port":30100,"kv_connector_extra_config":{"prefill":{"dp_size":1,"tp_size":8},"decode":{"dp_size":1,"tp_size":8}},"engine_id":"1"}'
```

### 节点一 · Router

使用 [vLLM Ascend v0.35.0rc1 官方 PD Router](https://github.com/vllm-project/vllm-ascend/blob/v0.35.0rc1/examples/disaggregated_prefill_v1/load_balance_proxy_server_example.py)。P、D 就绪后，在节点一的 P 容器内另开终端，将示例地址替换为两端的实际 IP。

```bash
curl -fsSL -o load_balance_proxy_server_example.py https://raw.githubusercontent.com/vllm-project/vllm-ascend/v0.35.0rc1/examples/disaggregated_prefill_v1/load_balance_proxy_server_example.py || exit 1
echo 'f5752a0900f519fba0f87edc5a46b6670671cf8a2b358c24b9bf4656576a72a3  load_balance_proxy_server_example.py' | sha256sum -c - || exit 1

export no_proxy=localhost,127.0.0.1,192.0.2.10,192.0.2.20
python3 load_balance_proxy_server_example.py --host 127.0.0.1 --port 18662 \
  --prefiller-hosts 192.0.2.10 --prefiller-ports 18661 \
  --decoder-hosts 192.0.2.20 --decoder-ports 18661 \
  --workers 1 --max-retries 1
```

节点一的本地请求入口为 `http://127.0.0.1:18662/v1/chat/completions`。
