#!/usr/bin/env bash
# One physical NPU per container, mapped to local device 0.
set -euo pipefail
mode=${1:?replicas or pd}
card=${2:?physical card index 0..7}
: "${NODE_IP:?Set NODE_IP}" "${NIC:?Set NIC}"
[[ $card =~ ^[0-7]$ ]] || exit 2
case "$mode" in
  replicas) role=replica; port=$((18440+card)) ;;
  pd)
    port=$((18347+card))
    if (( card < 4 )); then role=prefill; else role=decode; fi ;;
  *) exit 2 ;;
esac
kv_port=$((33470+10*card))
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY all_proxy
export NO_PROXY=127.0.0.1,localhost no_proxy=127.0.0.1,localhost
export ASCEND_RT_VISIBLE_DEVICES=0
export VLLM_HOST_IP="$NODE_IP" HCCL_IF_IP="$NODE_IP"
export GLOO_SOCKET_IFNAME="$NIC" TP_SOCKET_IFNAME="$NIC" HCCL_SOCKET_IFNAME="$NIC"
export HCCL_NPU_SOCKET_PORT_RANGE="$((62400+100*card))-$((62499+100*card))"
export PYTHONHASHSEED=0
export ASCEND_ENABLE_USE_FABRIC_MEM=1
export VLLM_USE_V2_MODEL_RUNNER=1
export PYTORCH_NPU_ALLOC_CONF=expandable_segments:True
export VLLM_EXECUTE_MODEL_TIMEOUT_SECONDS=3000

common=(
  --host 127.0.0.1
  --port "$port"
  --served-model-name Qwen4-35B-A3B-C8
  --quantization ascend
  --data-parallel-size 1
  --pipeline-parallel-size 1
  --enable-expert-parallel
  --data-parallel-address "$NODE_IP"
  --data-parallel-rpc-port "$((19345+card))"
  --master-addr "$NODE_IP"
  --master-port "$((29450+10*card))"
  --block-size 2048
  --max-model-len 135168
  --max-num-seqs 64
  --max-num-batched-tokens 8192
  --gpu-memory-utilization 0.9
  --engram-config '{"cpu_offload":true,"dp_shared_memory":false}'
  --tensor-parallel-size 1
  --trust-remote-code
  --enable-prefix-caching
  --enable-auto-tool-choice
  --tool-call-parser qwen4
  --reasoning-parser qwen4
  --async-scheduling
)

case "$role" in
  replica)
    export HCCL_BUFFSIZE=768
    export HCCL_BUFFSIZE_EP=768
    export VLLM_ENGINE_READY_TIMEOUT_S=2400
    extra=(
      --dtype bfloat16
      --limit-mm-per-prompt '{"image":{"count":1,"width":448,"height":448},"video":0}'
      --enable-chunked-prefill
      --compilation-config '{"cudagraph_mode":"FULL_DECODE_ONLY"}'
      --additional-config '{"enable_shared_expert_dp":true,"multistream_overlap_shared_expert":true,"enable_fused_mc2":0,"ascend_compilation_config":{"enable_static_kernel":false,"enable_super_kernel":false}}'
      --speculative-config '{"method":"mtp","num_speculative_tokens":3}'
    )
    ;;
  prefill)
    export VLLM_ASCEND_PLE_BACKEND=torch
    export VLLM_KV_CACHE_LAYOUT=BLHNC
    export VLLM_LOGGING_LEVEL=INFO
    export ACL_OP_INIT_MODE=1
    export VLLM_ENGINE_READY_TIMEOUT_S=2400
    export VLLM_USE_FASTOKENS=1
    export HCCL_BUFFSIZE=1024
    export LD_LIBRARY_PATH
    LD_LIBRARY_PATH="$(python -c 'import mooncake;print(next(iter(mooncake.__path__)))'):${LD_LIBRARY_PATH:-}"
    extra=(
      --generation-config auto
      --kv-cache-dtype auto
      --mamba-ssm-cache-dtype bfloat16
      --prefix-match-unit 128
      --enforce-eager
      --additional-config '{"enable_flashcomm1":true,"enable_cpu_binding":true,"enable_prefill_mc2":false,"enable_fused_mc2":0,"enable_shared_expert_dp":true,"multistream_overlap_shared_expert":true,"ascend_compilation_config":{"fuse_norm_quant":false}}'
      --speculative-config '{"method":"mtp","num_speculative_tokens":3,"enforce_eager":true}'
      --kv-transfer-config '{"kv_connector":"MooncakeConnectorV2","kv_role":"kv_producer","kv_port":'"$kv_port"',"kv_connector_extra_config":{"prefill":{"dp_size":1,"pp_size":1,"tp_size":1},"decode":{"dp_size":1,"pp_size":1,"tp_size":1}}}'
    )
    ;;
  decode)
    export VLLM_ASCEND_PLE_BACKEND=torch
    export VLLM_KV_CACHE_LAYOUT=BLHNC
    export VLLM_LOGGING_LEVEL=INFO
    export ACL_OP_INIT_MODE=1
    export VLLM_ENGINE_READY_TIMEOUT_S=4800
    export OMP_NUM_THREADS=1
    export OPENBLAS_NUM_THREADS=1
    export OMP_PROC_BIND=false
    export HCCL_BUFFSIZE=768
    export HCCL_BUFFSIZE_EP=1536
    export LD_LIBRARY_PATH
    LD_LIBRARY_PATH="$(python -c 'import mooncake;print(next(iter(mooncake.__path__)))'):${LD_LIBRARY_PATH:-}"
    extra=(
      --generation-config auto
      --kv-cache-dtype auto
      --mamba-ssm-cache-dtype bfloat16
      --prefix-match-unit 128
      --compilation-config '{"cudagraph_mode":"FULL_DECODE_ONLY"}'
      --additional-config '{"enable_flashcomm1":true,"enable_cpu_binding":true,"enable_shared_expert_dp":true,"multistream_overlap_shared_expert":true,"scheduler_config":{"recompute_scheduler_enable":true},"ascend_compilation_config":{"fuse_norm_quant":false,"enable_npugraph_ex":true,"enable_static_kernel":false,"enable_super_kernel":false}}'
      --speculative-config '{"method":"mtp","num_speculative_tokens":3,"enforce_eager":false}'
      --kv-transfer-config '{"kv_connector":"MooncakeConnectorV2","kv_role":"kv_consumer","kv_port":'"$kv_port"',"kv_connector_extra_config":{"prefill":{"dp_size":1,"pp_size":1,"tp_size":1},"decode":{"dp_size":1,"pp_size":1,"tp_size":1}}}'
    )
    ;;
esac
exec vllm serve /model "${common[@]}" "${extra[@]}"
