#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export MODEL_DIR="${MODEL_DIR:?source config.local.sh}"
test -d "$MODEL_DIR"
test "${FIRST_IP:?}" != "${SECOND_IP:?}"
case ${NODE_INDEX:?} in
 1) ip=$FIRST_IP; peer=$SECOND_IP; split=P;;
 2) ip=$SECOND_IP; peer=$FIRST_IP; split=D;;
 *) exit 1;;
esac
export KUBE_CONTEXT="${KUBE_CONTEXT:?select local context or standalone}"
arm=${1:?A or B}
[[ $arm == A ]] || exit 2
case ${2:-run} in run|preflight) ;; *) exit 2;; esac
case $arm in A) role=A;; B) role=$split;; *) exit 2;; esac
img=quay.io/ascend/vllm-ascend:v0.35.0rc1
name=ds1214-dual-$arm
test "$(ctr -n ds1214 images ls | awk -v i="$img" '$1==i{print $3}')" = sha256:5e043eb84ab423dfaec5deb437bd3fa9d254a7278c2f466250f36fab60a3358f
sha256sum -c recipe.sha
test ! -e stop
test -z "$(ss -lntH 'sport = :18661 or sport = :30000 or sport = :30100')"
nic=$(ip -4 route get "$peer" from "$ip" | awk 'NR==1{for(i=1;i<NF;i++)if($i=="dev") print $(i+1)}')
test -n "$nic"
ip -o -4 addr show dev "$nic" | grep -F " $ip/"
check_resources(){
  local info requests
  info=$(timeout 15 npu-smi info) || return 1
  [ "$(grep -c '910B4-1.*OK' <<< "$info")" = 8 ] || return 1
  if [[ $1 = start ]]; then
    [ "$(grep -c 'No running processes' <<< "$info")" = 8 ] || return 1
  else
    local pid
    for pid in $(awk -F'|' '$3 ~ /^ *[0-9]+ *$/ {print $3+0}' <<< "$info"); do
      grep -q "$cid" "/proc/$pid/cgroup" || return 1
    done
  fi
  if [[ $KUBE_CONTEXT != standalone ]]; then
  requests=$(kubectl --context "$KUBE_CONTEXT" --request-timeout=8s get pods -A -o json | jq -r '.items[]|select(.status.phase!="Succeeded" and .status.phase!="Failed")|select(any((.spec.containers + (.spec.initContainers // []))[]; (((.resources.requests//{})+(.resources.limits//{}))|keys|join(" ")|test("ascend|huawei.com/npu";"i")) or any(.volumeMounts[]?;.mountPath|test("^/dev/davinci"))))|.metadata.name') || return 1
  [ -z "$requests" ] || return 1
  fi
  awk '/^MemAvailable:/{print $2; exit !($2>134217728)}' /proc/meminfo
}
check_resources start
python3 repair/host_memory.py before
# Reclaiming cold file pages can take a minute. Recheck ownership.
check_resources start
if [[ ${2:-run} == preflight ]]; then
  echo 'Preflight passed. No model loaded.'
  exit 0
fi
args=()
for d in /dev/davinci{0..7} /dev/davinci_manager /dev/devmm_svm /dev/hisi_hdc; do args+=(--device "$d"); done
for d in /usr/local/dcmi /usr/local/Ascend/driver /usr/local/bin/npu-smi /etc/ascend_install.info /etc/hccn.conf /etc/localtime; do args+=(-v "$d:$d:ro"); done
cid=$(nerdctl -n ds1214 run -d --name "$name" --net host --ipc host --pull never --cap-add SYS_NICE --ulimit memlock=-1:-1 "${args[@]}" -v "$MODEL_DIR":/model:ro -v "$PWD:/recipe:ro" -e PEER_IP="$peer" -e ROLE="$role" -e NODE_IP="$ip" -e NIC="$nic" --entrypoint /bin/bash "$img" /recipe/serve.sh)
echo "$cid" > "$arm.cid"
trap 'nerdctl -n ds1214 stop -t 45 "$cid" || true' EXIT
python3 repair/pin_workers.py "$cid" > affinity.log 2>&1 &
pin_pid=$!
reclaim_pid=
early_pid=
loaded=0
while test ! -e stop; do
  date -Is
  test "$(nerdctl -n ds1214 inspect -f '{{.State.Running}}' "$cid")" = true
  check_resources active
  if [[ -n "$pin_pid" ]] && ! kill -0 "$pin_pid" 2>/dev/null; then
    wait "$pin_pid"
    pin_pid=
  fi
  if (( loaded == 0 )); then
    nerdctl -n ds1214 logs "$cid" > "$arm.startup.log" 2>&1
    if grep -Eq 'torch.OutOfMemoryError|EngineCore failed to start' "$arm.startup.log"; then
      exit 1
    fi
    # The sampler allocates UVA buffers as soon as a worker finishes.
    # Evict clean model pages during loading and verify after all ranks finish.
    if [[ -z "$early_pid" ]] && grep -q ' 60/83 ' "$arm.startup.log"; then
      python3 repair/host_memory.py loading &
      early_pid=$!
    fi
    if [[ -n "$reclaim_pid" ]]; then
      if ! kill -0 "$reclaim_pid" 2>/dev/null; then
        wait "$reclaim_pid"
        loaded=1
      fi
    elif [[ $(grep -c 'Model loading took' "$arm.startup.log" || true) -ge 8 ]]; then
      # Keep monitoring allocations and foreign processes during file-cache eviction.
      (if [[ -n "$early_pid" ]]; then while kill -0 "$early_pid" 2>/dev/null; do sleep 1; done; fi; if ! python3 repair/host_memory.py loaded; then
        [[ $role = A ]] || exit 1
        check_resources active
        python3 repair/compact_loaded.py
        python3 repair/host_memory.py verify
      fi) &
      reclaim_pid=$!
    elif grep -q 'Application startup complete' "$arm.startup.log"; then
      echo 'Missing weight-load milestone' >&2
      exit 1
    fi
    sleep 4
  else
    sleep 10
  fi
done
