#!/usr/bin/env bash
# Run on the host from the runbook directory.
set -euo pipefail
cd "$(dirname "$0")"
mode=${1:?replicas or pd}
action=${2:?start, check or stop}
case "$mode" in
  replicas) base=18440; order=(0 1 2 3 4 5 6 7) ;;
  pd) base=18347; order=(0 4 1 5 2 6 3 7) ;;
  *) exit 2 ;;
esac
prefix="qwen4-c8-$mode"
ctl() { nerdctl -n "${NS:-k8s.io}" "$@"; }
probe() { local response; response=$(curl --noproxy '*' -fsS --max-time 5 "http://127.0.0.1:$1/v1/models") || return 1; grep -q 'Qwen4-35B-A3B-C8' <<< "$response"; }
case "$action" in
  stop)
    # Clean up only the exact IDs created by this launch.
    for n in router "${order[@]}"; do
      file=".run/$prefix-$n.cid"
      [[ -s $file ]] || continue
      id=$(cat "$file")
      ctl stop "$id"
      ctl rm "$id"
      rm "$file"
    done
    exit 0 ;;
  check)
    for i in "${order[@]}"; do probe "$((base+i))"; echo "ready $((base+i))"; done
    probe 18510
    echo "ready 18510"
    exit 0 ;;
  start) ;;
  *) exit 2 ;;
esac

: "${NODE_IP:?}" "${NIC:?}" "${MODEL:?}"
[[ $MODEL == /* && -s $MODEL/config.json ]]
image=quay.io/ascend/vllm-ascend:nightly-releases-v0.35.0rc
digest=sha256:2906e38940bf6d24b8f555ea3d7b56229424b4652bfdce5667d032ab4b08c380
ctr -n "${NS:-k8s.io}" images ls | awk -v img="$image" '$1==img{print $3}' | grep -Fx "$digest" ||
  { echo 'Check local image tag and digest' >&2; exit 1; }
mkdir -p .run
if compgen -G '.run/qwen4-c8-*.cid' >/dev/null; then
  echo 'Check .run and stop the previous topology first' >&2
  exit 1
fi
ports=(18510)
for i in "${order[@]}"; do
  ports+=("$((base+i))" "$((19345+i))" "$((29450+10*i))")
  if [[ $mode == pd ]]; then ports+=("$((33470+10*i))"); fi
done
for p in "${ports[@]}"; do
  if [[ -n $(ss -H -lnt "sport = :$p") ]]; then echo "Port $p busy" >&2; exit 1; fi
done

read -r -a cpus <<< "${CPU_SETS:-144-167 168-191 96-119 120-143 0-23 24-47 48-71 72-95}"
[[ ${#cpus[@]} == 8 ]]
launch() {
  local name="$prefix-$1" id
  shift
  id=$(ctl run -d --pull never --net host --name "$name" "$@")
  printf '%s\n' "$id" >".run/$name.cid"
  echo "Started $name"
}
for i in "${order[@]}"; do
  launch "$i" --shm-size 96g --cpuset-cpus "${cpus[i]}" \
    --device "/dev/davinci$i" --device /dev/davinci_manager \
    --device /dev/devmm_svm --device /dev/hisi_hdc \
    -v /usr/local/Ascend/driver:/usr/local/Ascend/driver:ro \
    -v /usr/local/dcmi:/usr/local/dcmi:ro \
    -v /usr/local/sbin/npu-smi:/usr/local/bin/npu-smi:ro \
    -v /etc/ascend_install.info:/etc/ascend_install.info:ro \
    -v /etc/hccn.conf:/etc/hccn.conf:ro \
    -v "$MODEL:/model:ro" -v "$PWD/serve.sh:/recipe.sh:ro" \
    -e NODE_IP="$NODE_IP" -e NIC="$NIC" --entrypoint /bin/bash "$image" /recipe.sh "$mode" "$i"
  sleep 5
done

wait_ready() {
  local end=$((SECONDS+$3))
  until probe "$2" 2>/dev/null; do
    if (( SECONDS >= end )) || [[ $(ctl inspect -f '{{.State.Running}}' "$prefix-$1") != true ]]; then
      ctl logs --tail 60 "$prefix-$1" >&2
      return 1
    fi
    sleep 5
  done
  echo "ready $2"
}
for i in "${order[@]}"; do wait_ready "$i" "$((base+i))" 5100; done
if [[ $mode == replicas ]]; then
  router=(/mix.py)
else
  hosts=(127.0.0.1 127.0.0.1 127.0.0.1 127.0.0.1)
  router=(/vllm-workspace/vllm-ascend/examples/disaggregated_prefill_v1/load_balance_proxy_server_example.py
    --host 127.0.0.1 --port 18510
    --prefiller-hosts "${hosts[@]}" --prefiller-ports 18347 18348 18349 18350
    --decoder-hosts "${hosts[@]}" --decoder-ports 18351 18352 18353 18354
    --max-retries 1)
fi
launch router -v "$PWD/mix.py:/mix.py:ro" -e NO_PROXY=127.0.0.1,localhost \
  -e no_proxy=127.0.0.1,localhost --entrypoint python "$image" "${router[@]}"
wait_ready router 18510 120
