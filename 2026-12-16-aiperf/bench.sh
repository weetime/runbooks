#!/usr/bin/env bash
# Linux ARM64. Only Docker and standard shell utilities are needed on the host.
set +x
set -euo pipefail
umask 077
image=swr.cn-north-4.myhuaweicloud.com/runner/ascend-aiperf:0.15.0-r3
out=
config=
interactive=no
check=no
explicit_image=no
stdin_key=no
SECONDS=0
log() { printf '[%s] %s\n' "$(date '+%F %T')" "$*"; }
stamp() {
  local line
  while IFS= read -r line || [[ -n $line ]]; do log "$line"; done
}
fail() { log "$*" >&2; exit 1; }
action=run
case ${1:-} in
  init|run) action=$1; shift ;;
esac
while (($#)); do
  case $1 in
    --config) config=${2:?缺少配置路径}; shift 2 ;;
    --interactive) interactive=yes; shift ;;
    --check) check=yes; shift ;;
    --image) explicit_image=yes; image=${2:?缺少镜像名}; shift 2 ;;
    --out) out=${2:?缺少输出目录}; shift 2 ;;
    --key-stdin) stdin_key=yes; shift ;;
    -h|--help) echo 'bash bench.sh init [--config 文件]'; echo 'bash bench.sh run [--config 文件 | --interactive] [--check] [--image 镜像名] [--out 结果目录] [--key-stdin]'; exit ;;
    *) fail "未知选项 $1" ;;
  esac
done
if [[ $interactive == yes ]]; then
  [[ $action == run && ! $config ]] || fail '--interactive 仅用于无配置的 run'
else
  config=${config:-./config.yaml}
  if [[ ! -e $config && ! -L $config ]]; then
    (set -C; cat > "$config" <<'TEMPLATE'
# quick 运行 Q01–Q06，standard 运行 S01–S18，all 运行全部。
profile: quick
chat_mode: brief         # S07/S13 用 brief 简答或 raw 原文回归
cases: all               # 也可填 [Q03, Q05]，或切换到 standard 后填 [S01, S07]
samples: 128             # 增强测试每档样本上限
max_concurrency: 80      # 并发上限，不会新增档位
max_context: 0           # 0 表示读取 /v1/models；服务不返回窗口时请填写
rates: [0.5, 1, 2]       # S13 每秒请求数
base_url: "http://127.0.0.1:8000/v1"
model: "Qwen2.5-0.5B-Instruct"
# Q01、Q02 和增强测试需要测试机上含 tokenizer.json 的目录，其他模型请换成对应路径。
tokenizer_dir: "/data/share/models/ModelScope/Qwen2.5-0.5B-Instruct"
repeat: 1
out: "./out"
# 无鉴权保持空字符串。有鉴权建议填单行密钥文件的绝对路径。
api_key_file: ""
api_key: ""
TEMPLATE
    )
    log "已生成 ${config}。请核对服务地址、模型、分词器路径和鉴权，再执行 run。"
    exit 0
  elif [[ $action == init ]]; then
    log "保留已有配置 ${config}，未覆盖。"
    exit 0
  fi
fi
command -v docker >/dev/null || fail '需要 Docker'
docker info >/dev/null 2>&1 || fail '无法连接 Docker，请检查服务和权限'
[[ $image != -* ]] || fail '镜像名无效'
if [[ $explicit_image == no ]] && docker image inspect ascend-aiperf:0.15.0-r3 >/dev/null 2>&1; then
  image=ascend-aiperf:0.15.0-r3
fi
unset bench_key parsed cfg
if [[ $config ]]; then
  [[ -f $config && -r $config ]] || fail '无法读取配置文件'
  [[ $stdin_key == no ]] || fail '配置模式请使用 api_key_file 或 api_key'
  log "使用配置 $config"
  # Parse with the image's PyYAML. Never source YAML or echo its contents.
  parsed=$(docker run --rm -i --network none --entrypoint python3 "$image" /opt/b4/scripts/config_v5.py < "$config") || fail '读取配置失败'
  mapfile -t cfg <<<"$parsed"
  unset parsed
  [[ ${#cfg[@]} == 10 && ${cfg[9]} == END ]] || fail '配置格式不正确'
  out=${out:-${cfg[5]}}
  bench_key=${cfg[7]}
  if [[ ${cfg[6]} ]]; then
    [[ ! $bench_key ]] || fail 'api_key 和 api_key_file 只能选一个'
    [[ -f ${cfg[6]} && -r ${cfg[6]} ]] || fail '无法读取 api_key_file'
    bench_key=$(<"${cfg[6]}")
    [[ $bench_key && $bench_key != *$'\n'* ]] || fail '密钥文件应为单行且非空'
  fi
  unset 'cfg[7]'
fi
out=${out:-out}
ask() {
  if [[ $config ]]; then
    answer=${cfg[$3]}
    return
  fi
  printf '%s [%s] ' "$1" "$2"
  IFS= read -r answer || fail '输入中断'
  answer=${answer:-$2}
}
if [[ $config ]]; then
  IFS=, read -ra selected <<<"${cfg[0]}"
  opts=${cfg[8]}
else
  opts='{"profile":"legacy"}'
  names=(accuracy performance sharegpt rag pg19 tool agent)
  [[ $config ]] || echo '1 数学精度   2 生成性能   3 ShareGPT   4 RAG   5 PG-19   6 工具调用   7 Agent'
  ask '选择编号，多个用逗号分隔' all 0
  raw=${answer//，/ }
  raw=${raw//,/ }
  [[ $raw != all ]] || raw='1 2 3 4 5 6 7'
  read -ra choices <<<"$raw"
  (("${#choices[@]}")) || fail '请选择场景'
  flags=()
  for i in "${choices[@]}"; do
    [[ $i =~ ^[1-7]$ ]] || fail '请输入 all 或编号 1–7'
    flags[i]=yes
    if [[ $i == 7 ]]; then flags[6]=yes; fi
  done
  selected=()
  for i in {1..7}; do
    if [[ ${flags[i]:-} ]]; then selected+=("${names[i-1]}"); fi
  done
fi
cases=$(IFS=,; echo "${selected[*]}")
ask '服务地址，可带 /v1' http://127.0.0.1:8000 1
url=$answer
[[ $url =~ ^https?://[^/?#@[:space:]]+(/[^?#@[:space:]]*)?$ ]] || fail '请填写不含凭据和查询参数的 HTTP(S) 地址'
default=Qwen2.5-0.5B-Instruct
ask '模型 ID' "$default" 2
model=$answer
mounts=()
if [[ ,$cases, == *,accuracy,* || ,$cases, == *,performance,* || ,$cases, == *,S[0-9][0-9],* ]]; then
  ask '测试机上含 tokenizer.json 的模型或分词器目录' '' 3
  [[ -n $answer && -f $answer/tokenizer.json ]] || fail 'Q01、Q02 和增强测试需要填写本机含 tokenizer.json 的目录，请检查 tokenizer_dir'
  tokenizer=$(cd -- "$answer" && pwd -P)
  [[ $tokenizer != *,* ]] || fail '分词器路径不能含逗号'
  mounts+=(--mount "type=bind,src=$tokenizer,dst=/tokenizer,readonly")
  log "只读挂载 $tokenizer → /tokenizer"
fi
ask '轮数' 1 4
repeat=$answer
[[ $repeat =~ ^([1-9][0-9]?|100)$ ]] || fail '轮数需为 1–100'
log "计划 $repeat 轮，每轮 ${#selected[@]} 项 | 模型 $model | 服务 $url"
if [[ ! $config ]]; then
  ask '确认执行？输入 y 开始' n
  case $answer in y|Y|yes) ;; *) echo 已取消; exit 2 ;; esac
  [[ -t 0 || $stdin_key == yes ]] || fail '请使用交互终端或 --key-stdin'
  unset bench_key
  printf 'API Key（隐藏输入，无鉴权直接回车） '
  IFS= read -rs bench_key || fail '未收到密钥行'
  echo
fi
mkdir -p -- "$out"
out=$(cd -- "$out" && pwd -P)
[[ $out != *,* ]] || fail '输出路径不能含逗号'
prefix=
if [[ $check == yes ]]; then prefix=check-; fi
dest=$(mktemp -d "$out/${prefix}$(date +%Y%m%d-%H%M%S)-XXXXXXXX")
log "结果目录 $dest" | tee "$dest/console.log"
log "计划 $cases | 共 $repeat 轮" >> "$dest/console.log"
log "检查镜像、AIPerf 和数据集 $image" | tee -a "$dest/console.log"
docker run --rm --network none "$image" verify >"$dest/verify.log" || fail "镜像校验失败，查看 $dest/verify.log"
tmp=$(mktemp -d /tmp/aiperf-XXXXXXXX)
cleanup() {
  for file in "$tmp/runner.cid" "$tmp/relay.cid"; do
    if [[ -s $file ]]; then docker rm -f "$(<"$file")" >/dev/null 2>&1 || true; fi
  done
  rm -rf -- "$tmp"
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP
# The two containers share only a private Unix socket for the API relay.
mkdir "$tmp/shared"
printf '%s\n' "$bench_key" | docker run --rm -i --network host --user "$(id -u):$(id -g)" \
  --cidfile "$tmp/relay.cid" --mount "type=bind,src=$tmp/shared,dst=/relay" \
  --entrypoint python3 "$image" /opt/b4/scripts/runner_v5.py relay "$url" 2> >(stamp | tee -a "$dest/console.log" >&2) &
relay_pid=$!
unset bench_key
for ((n=0;n<300;n++)); do
  [[ ! -S $tmp/shared/api.sock ]] || break
  kill -0 "$relay_pid" 2>/dev/null || fail '服务转发启动失败'
  sleep 0.1
done
[[ -S $tmp/shared/api.sock ]] || fail '服务转发启动超时'
status=0
docker run --rm --network none --shm-size 1g --cidfile "$tmp/runner.cid" \
  --mount "type=bind,src=$tmp/shared,dst=/relay,readonly" \
  --mount "type=bind,src=$dest,dst=/out" "${mounts[@]}" \
  --entrypoint python3 "$image" -u /opt/b4/scripts/runner_v5.py run "$cases" "$model" "$repeat" "$url" "$image" "$check" "$opts" \
  2>&1 | stamp | tee -a "$dest/console.log" || status=$?
case $status in
  0) result=测试通过; if [[ $check == yes ]]; then result=预检通过; fi ;;
  3) result=有待复核或跳过项 ;;
  *) result=执行失败 ;;
esac
elapsed=$SECONDS
log "$result | 总耗时 $(printf '%02d:%02d' "$((elapsed/60))" "$((elapsed%60))") | 退出码 $status" | tee -a "$dest/console.log"
log "结果目录 $dest" | tee -a "$dest/console.log"
exit "$status"
