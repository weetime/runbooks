#!/usr/bin/env bash
# Linux ARM64. Only Docker and standard shell utilities are needed on the host.
set +x
set -euo pipefail
umask 077
image=swr.cn-north-4.myhuaweicloud.com/runner/ascend-aisbench:20261214-v4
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
# 按服务实际值修改。cases 可用 all 或编号列表，如 [3, 5, 7]。
cases: all
base_url: "http://127.0.0.1:8000/v1"
model: "Qwen2.5-0.5B-Instruct"
# 性能测试需要测试机上含 tokenizer.json 的目录，其他模型请换成对应路径。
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
if [[ $explicit_image == no ]] && docker image inspect ascend-aisbench:20261214-v4 >/dev/null 2>&1; then
  image=ascend-aisbench:20261214-v4
fi
unset bench_key parsed cfg
if [[ $config ]]; then
  [[ -f $config && -r $config ]] || fail '无法读取配置文件'
  [[ $stdin_key == no ]] || fail '配置模式请使用 api_key_file 或 api_key'
  log "使用配置 $config"
  # Parse with the image's PyYAML. Never source YAML or echo its contents.
  parser=$(cat <<'YAML_READER'
import sys
import yaml

class Unique(yaml.SafeLoader):
    def construct_mapping(self, node, deep=False):
        result = super().construct_mapping(node, deep)
        if len(result) != len(node.value):
            sys.exit("配置字段重复")
        return result

try:
    data = yaml.load(sys.stdin, Loader=Unique)
except Exception:
    sys.exit("YAML 格式错误，请检查缩进、引号和字段类型")
allowed = {"cases", "base_url", "model", "tokenizer_dir", "repeat", "out", "api_key_file", "api_key"}
if not isinstance(data, dict) or set(data) - allowed:
    sys.exit("配置需要是单层映射，仅支持 " + ", ".join(sorted(allowed)))

def field(name, default=None):
    value = data.get(name, default)
    if not isinstance(value, str) or not value.isprintable() or value != value.strip() or (not value and default != ""):
        sys.exit("请检查配置字段 " + name)
    return value

choices = data.get("cases", "all")
if isinstance(choices, list) and choices and all(type(x) == int and 1 <= x <= 7 for x in choices):
    choices = ",".join(map(str, choices))
elif choices != "all":
    sys.exit("cases 请填 all 或编号列表，例如 [3, 5, 7]")
repeat = data.get("repeat", 1)
if type(repeat) != int or not 1 <= repeat <= 100:
    sys.exit("repeat 应为 1 到 100 的整数")
print(choices, field("base_url"), field("model"), field("tokenizer_dir", ""),
      repeat, field("out", "./out"), field("api_key_file", ""), field("api_key", ""), "END", sep="\n")
YAML_READER
)
  parsed=$(docker run --rm -i --network none --entrypoint python3 "$image" -c "$parser" < "$config") || fail '读取配置失败'
  mapfile -t cfg <<<"$parsed"
  unset parsed
  [[ ${#cfg[@]} == 9 && ${cfg[8]} == END ]] || fail '配置格式不正确'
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
cases=$(IFS=,; echo "${selected[*]}")
ask '服务地址，可带 /v1' http://127.0.0.1:8000 1
url=$answer
[[ $url =~ ^https?://[^/?#@[:space:]]+(/[^?#@[:space:]]*)?$ ]] || fail '请填写不含凭据和查询参数的 HTTP(S) 地址'
default=Qwen2.5-0.5B-Instruct
ask '模型 ID' "$default" 2
model=$answer
mounts=()
if [[ ${flags[2]:-} ]]; then
  ask '测试机上含 tokenizer.json 的模型或分词器目录' '' 3
  [[ -n $answer && -f $answer/tokenizer.json ]] || fail '性能测试需要填写本机含 tokenizer.json 的目录，请检查 tokenizer_dir'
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
log "检查镜像、AISBench 和数据集 $image" | tee -a "$dest/console.log"
docker run --rm --network none "$image" verify >"$dest/verify.log" || fail "镜像校验失败，查看 $dest/verify.log"
tmp=$(mktemp -d /tmp/aisbench-XXXXXXXX)
cleanup() {
  for file in "$tmp/runner.cid" "$tmp/relay.cid"; do
    if [[ -s $file ]]; then docker rm -f "$(<"$file")" >/dev/null 2>&1 || true; fi
  done
  rm -rf -- "$tmp"
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP
# The two containers share only a private Unix socket and the helper below.
mkdir "$tmp/shared"
cat >"$tmp/shared/helper.py" <<'PYTHON'
import time
import hashlib
import http.client
import http.server
from pathlib import Path
import select
import socket
import socketserver
import sys
import threading
import urllib.parse

def endpoint(raw):
    url = urllib.parse.urlsplit(raw)
    if (url.scheme not in ("http", "https") or not url.hostname or url.username is not None
            or url.query or url.fragment or url.port == 0):
        raise ValueError("请提供 HTTP(S) 服务地址，不能包含凭据、参数或片段")
    path = url.path.rstrip("/")
    if path.endswith("/v1"):
        path = path[:-3]
    return url._replace(path=path)


class Relay(http.server.BaseHTTPRequestHandler):
    def address_string(self):
        return "local"

    def log_message(self, *args):
        pass

    def forward(self):
        if (self.command, self.path) not in {
            ("GET", "/v1/models"), ("GET", "/metrics"),
            ("POST", "/v1/chat/completions"), ("POST", "/v1/completions")
        }:
            return self.send_error(404)
        url = self.server.target
        client = http.client.HTTPSConnection if url.scheme == "https" else http.client.HTTPConnection
        conn = client(url.hostname, url.port, timeout=420)
        headers = {"Content-Type": "application/json", "Accept-Encoding": "identity"}
        if self.server.key:
            headers["Authorization"] = "Bearer " + self.server.key
        started = False
        try:
            length = int(self.headers.get("Content-Length", "0"))
            if not 0 <= length <= 64 * 1024 * 1024 or self.headers.get("Transfer-Encoding"):
                return self.send_error(400)
            body = self.rfile.read(length) if length else None
            conn.request(self.command, url.path + self.path, body, headers)
            response = conn.getresponse()
            if response.status != 200:
                print("服务返回 HTTP", response.status, self.path, file=sys.stderr)
                return self.send_error(response.status)
            self.send_response(200)
            self.send_header("Content-Type", response.getheader("Content-Type", "application/json"))
            self.send_header("Connection", "close")
            self.end_headers()
            started = True
            while True:
                part = response.read1(65536)
                if not part:
                    break
                self.wfile.write(part)
            if self.command == "POST":
                try:
                    with open("/relay/responses", "ab") as counter:
                        counter.write(b".")
                except OSError:
                    pass
        except (http.client.HTTPException, OSError, ValueError) as error:
            if isinstance(error, ConnectionRefusedError):
                print("无法连接", url.geturl(), "请先启动推理服务，或修改服务地址和端口。测试镜像不会启动模型。", file=sys.stderr)
            else:
                print("转发失败", type(error).__name__, self.path, file=sys.stderr)
            if not started:
                self.send_error(502)
        finally:
            conn.close()

    do_GET = do_POST = forward


class LocalBridge(socketserver.BaseRequestHandler):
    def handle(self):
        with socket.socket(socket.AF_UNIX) as remote:
            remote.connect("/relay/api.sock")
            streams = {self.request: remote, remote: self.request}
            while streams:
                readable, _, _ = select.select(list(streams), [], [], 450)
                if not readable:
                    break
                for stream in readable:
                    part = stream.recv(65536)
                    if not part:
                        streams.pop(stream).shutdown(socket.SHUT_WR)
                    else:
                        streams[stream].sendall(part)


LABELS = dict(accuracy="数学精度", performance="生成性能", sharegpt="ShareGPT 对话",
              rag="RAG 文档问答", pg19="PG-19 长文", tool="工具调用", agent="Agent 多轮会话")


def duration(seconds):
    minutes, seconds = divmod(int(seconds), 60)
    return f"{minutes:02d}:{seconds:02d}"


def responses():
    try:
        return Path("/relay/responses").stat().st_size
    except OSError:
        return 0


def highlight(case, row):
    if row.get("detail"):
        return str(row["detail"]).replace("\n", " ")[:240]
    if case == "accuracy":
        n = row["requests"]
        score = row["accuracy_percent"]
        return f"答对 {round(n * score / 100)}/{n}，正确率 {score:g}%"
    if case == "performance":
        return f"首 token {row['ttft']}，每 token {row['tpot']}，输出 {row['output_throughput']}"
    if case == "agent":
        return f"有效 {row['valid']}/6 轮"
    if case == "tool":
        return "工具结果已回传" if row.get("feedback") else "请复核工具结果"
    usage = row.get("usage") or {}
    return f"输入 {usage.get('prompt_tokens', '-')}，输出 {usage.get('completion_tokens', '-')} token"


class Progress:
    """Format the v4 runner's structured print events without changing its scoring."""
    def __init__(self, cases, rounds):
        self.cases = cases
        self.rounds = rounds
        self.total = len(cases) * rounds
        self.counts = dict(PASS=0, REVIEW=0, ERROR=0, SKIP=0)
        self.worker = None

    def stop(self):
        if self.worker:
            self.event.set()
            self.worker.join()
            self.worker = None

    def heartbeat(self, case, baseline):
        while not self.event.wait(10):
            extra = ""
            if case == "agent":
                try:
                    lines = (self.folder / "gate/turns.jsonl").read_bytes().count(b"\n")
                except OSError:
                    lines = 0
                extra = f" | 已记录 {lines}/6 轮"
            elif case in ("accuracy", "performance"):
                n = max(0, responses() - baseline)
                extra = f" | 已收到 {n} 次响应（含预热）" if n else " | 等待首次响应"
            print(f"{self.title} | 运行中 {duration(time.monotonic() - self.start)}{extra}", flush=True)

    def __call__(self, *args, **kwargs):
        if len(args) != 2:
            return print(*args, **kwargs)
        key, value = args
        if key == "Log:":
            return
        case = value if key == "Running:" else key
        if case not in self.cases:
            return print(*args, **kwargs)
        title = f"[轮次 {self.index}/{self.rounds} · 用例 {self.cases.index(case)+1}/{len(self.cases)}] {LABELS[case]}"
        if key == "Running:":
            self.stop()
            self.title = title
            self.start = time.monotonic()
            print(f"{title} | 开始", flush=True)
            self.event = threading.Event()
            self.worker = threading.Thread(target=self.heartbeat, args=(case, responses()), daemon=True)
            self.worker.start()
            return
        running = self.worker is not None
        self.stop()
        status = value["status"]
        self.counts[status] += 1
        done = sum(self.counts.values())
        elapsed = f" {duration(time.monotonic() - self.start)}" if running else ""
        try:
            info = highlight(case, value)
        except (KeyError, TypeError, ValueError):
            info = "详见 summary.json"
        print(f"{title} | {status}{elapsed} | {info} | 总进度 {done}/{self.total} ({done*100//self.total}%)", flush=True)

    def summary(self):
        c = self.counts
        pending = self.total - sum(c.values())
        print(f"执行汇总 | 通过 {c['PASS']} | 复核 {c['REVIEW']} | 错误 {c['ERROR']} | 跳过 {c['SKIP']} | 未执行 {pending}", flush=True)


def inside():
    sys.path.insert(0, "/opt/b4/scripts")
    import run
    selected = sys.argv[2].split(",")
    model = sys.argv[3]
    repeat = int(sys.argv[4])
    data = run.ROOT / "datasets"
    output = Path("/out")
    plan = dict(cases=selected, model=model, repeat=repeat, url=sys.argv[5], image=sys.argv[6])
    run.write(output / "plan.json", plan)
    with socketserver.ThreadingTCPServer(("127.0.0.1", 0), LocalBridge) as bridge:
        bridge.daemon_threads = True
        threading.Thread(target=bridge.serve_forever, daemon=True).start()
        port = bridge.server_address[1]
        metadata = dict(model=model, version="20261214-v4", repeat=repeat,
                        inputs=run.check_inputs(data, selected),
                        options={name: run.policy(name) for name in selected})
        if "performance" in selected:
            metadata["tokenizer_sha256"] = hashlib.sha256(Path("/tokenizer/tokenizer.json").read_bytes()).hexdigest()
        models = run.request("http://127.0.0.1:%d/v1/models" % port)
        run.require(any(entry["id"] == model for entry in models["data"]), "模型 ID 不匹配")
        if {"accuracy", "performance"}.intersection(selected):
            metadata["finish_before"] = run.finish_counts(port, model)
        if sys.argv[7] == "yes":
            print("预检通过，未发送推理请求", flush=True)
            return 0
        print("预检通过，开始测试", flush=True)
        progress = Progress(selected, repeat)
        run.print = progress
        codes = []
        for index in range(1, repeat + 1):
            folder = output if repeat == 1 else output / ("round-%03d" % index)
            folder.mkdir(exist_ok=True)
            progress.index, progress.folder = index, folder
            try:
                code = run.run_round(folder, selected, data, model, port, dict(metadata, round=index))
            finally:
                progress.stop()
            codes.append(code)
            run.write(output / "rounds.json", {"requested": repeat, "exit_codes": codes})
            if code == 1:
                break
        progress.summary()
        return 1 if 1 in codes else max(codes)



if sys.argv[1] == "relay":
    target = endpoint(sys.argv[2])
    line = sys.stdin.readline()
    if not line:
        sys.exit("未收到密钥行")
    key = line.strip()
    if key and (not key.isascii() or not key.isprintable()):
        sys.exit("API Key 含非法字符")
    with socketserver.ThreadingUnixStreamServer("/relay/api.sock", Relay) as proxy:
        proxy.target, proxy.key = target, key
        proxy.serve_forever()
else:
    try:
        sys.exit(inside())
    except (ValueError, OSError, KeyError, http.client.HTTPException) as error:
        sys.exit("预检失败 %s" % error)
PYTHON
printf '%s\n' "$bench_key" | docker run --rm -i --network host --user "$(id -u):$(id -g)" \
  --cidfile "$tmp/relay.cid" --mount "type=bind,src=$tmp/shared,dst=/relay" \
  --entrypoint python3 "$image" /relay/helper.py relay "$url" 2> >(stamp | tee -a "$dest/console.log" >&2) &
relay_pid=$!
unset bench_key
for ((n=0;n<300;n++)); do
  [[ ! -S $tmp/shared/api.sock ]] || break
  kill -0 "$relay_pid" 2>/dev/null || fail '服务转发启动失败'
  sleep 0.1
done
[[ -S $tmp/shared/api.sock ]] || fail '服务转发启动超时'
status=0
docker run --rm --network none --cidfile "$tmp/runner.cid" \
  --mount "type=bind,src=$tmp/shared,dst=/relay,readonly" \
  --mount "type=bind,src=$dest,dst=/out" "${mounts[@]}" \
  --entrypoint python3 "$image" -u /relay/helper.py run "$cases" "$model" "$repeat" "$url" "$image" "$check" \
  2>&1 | stamp | tee -a "$dest/console.log" || status=$?
case $status in
  0) result=测试通过; if [[ $check == yes ]]; then result=预检通过; fi ;;
  3) result=需要复核 ;;
  *) result=执行失败 ;;
esac
elapsed=$SECONDS
log "$result | 总耗时 $(printf '%02d:%02d' "$((elapsed/60))" "$((elapsed%60))") | 退出码 $status" | tee -a "$dest/console.log"
log "结果目录 $dest" | tee -a "$dest/console.log"
exit "$status"
