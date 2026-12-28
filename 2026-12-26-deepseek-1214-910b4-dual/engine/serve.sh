set -eo pipefail
export VLLM_USE_V2_MODEL_RUNNER=1
export VLLM_ENGINE_READY_TIMEOUT_S=3600
export PYTORCH_NPU_ALLOC_CONF=expandable_segments:True
export HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1 PYTHONUNBUFFERED=1
export ASCEND_RT_VISIBLE_DEVICES=0,1,2,3,4,5,6,7
export VLLM_HOST_IP="${NODE_IP:?}" HCCL_IF_IP="$NODE_IP"
export GLOO_SOCKET_IFNAME="${NIC:?}" TP_SOCKET_IFNAME="$NIC" HCCL_SOCKET_IFNAME="$NIC"
export no_proxy=localhost,127.0.0.1,$NODE_IP,${PEER_IP:?}
if [[ -f /usr/lib/aarch64-linux-gnu/libjemalloc.so.2 ]]; then
  export LD_PRELOAD="/usr/lib/aarch64-linux-gnu/libjemalloc.so.2${LD_PRELOAD:+:$LD_PRELOAD}"
fi
batch=4096
seqs=32
opts=()
spec='{"method":"dspark","num_speculative_tokens":5,"enforce_eager":true}'
add='{"enable_cpu_binding":true,"ascend_compilation_config":{"enable_npugraph_ex":false,"enable_static_kernel":false}}'
case "${ROLE:?}" in
 A) opts+=(--enable-prefix-caching);;
 P) seqs=16; opts+=(--enforce-eager --enable-prefix-caching)
    spec='{"method":"dspark","num_speculative_tokens":5}';;
 D) batch=400; opts+=(--no-enable-prefix-caching --async-scheduling)
    add='{"enable_cpu_binding":true,"recompute_scheduler_enable":true,"ascend_compilation_config":{"enable_npugraph_ex":false,"enable_static_kernel":false}}';;
 *) exit 2;;
esac
if [[ $ROLE != A ]]; then opts+=(--kv-transfer-config "$(cat /recipe/$ROLE.json)"); fi
exec vllm serve /model --host "$NODE_IP" --port 18661 --served-model-name deepseek-v4.1-flash-1214 \
 --trust-remote-code --quantization ascend --data-parallel-size 1 --tensor-parallel-size 8 --enable-expert-parallel \
 --max-model-len 1048576 --max-num-batched-tokens "$batch" --max-num-seqs "$seqs" \
 --gpu-memory-utilization 0.90 --block-size 128 --enable-prompt-tokens-details \
 --model-loader-extra-config '{"enable_multithread_load":true,"num_threads":128}' --safetensors-load-strategy lazy \
 --tokenizer-mode deepseek_v41 --reasoning-parser deepseek_v41 --tool-call-parser deepseek_v41 --enable-auto-tool-choice \
 --speculative-config "$spec" --compilation-config '{"cudagraph_mode":"FULL_DECODE_ONLY"}' \
 --engram-config '{"cpu_offload":true,"dp_shared_memory":false}' --additional-config "$add" "${opts[@]}"
