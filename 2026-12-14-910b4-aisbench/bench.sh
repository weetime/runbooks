#!/usr/bin/env bash
# Linux ARM64. Only Docker and standard shell utilities are needed on the host.
set +x
set -euo pipefail
umask 077
image=swr.cn-north-4.myhuaweicloud.com/runner/ascend-aisbench:20261214-v4
out=out
stdin_key=no
fail() { echo "$*" >&2; exit 1; }
while (($#)); do
  case $1 in
    --image) image=${2:?缺少镜像名}; shift 2 ;;
    --out) out=${2:?缺少输出目录}; shift 2 ;;
    --key-stdin) stdin_key=yes; shift ;;
    -h|--help) echo 'bash bench.sh [--image 镜像名] [--out 结果目录] [--key-stdin]'; exit ;;
    *) fail "未知选项 $1" ;;
  esac
done
command -v docker >/dev/null || fail '需要 Docker'
[[ $image != -* ]] || fail '镜像名无效'
ask() {
  printf '%s [%s] ' "$1" "$2"
  IFS= read -r answer || fail '输入中断'
  answer=${answer:-$2}
}
names=(accuracy performance sharegpt rag pg19 tool agent)
echo '1 数学精度   2 生成性能   3 ShareGPT   4 RAG   5 PG-19   6 工具调用   7 Agent'
ask '选择编号，多个用逗号分隔' all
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
ask '服务地址，可带 /v1' http://127.0.0.1:8000
url=$answer
[[ $url =~ ^https?://[^/?#@[:space:]]+(/[^?#@[:space:]]*)?$ ]] || fail '请填写不含凭据和查询参数的 HTTP(S) 地址'
default=Qwen2.5-0.5B-Instruct
ask '模型 ID' "$default"
model=$answer
mounts=()
if [[ ${flags[2]:-} ]]; then
  builtin=''
  if [[ $model == "$default" ]]; then builtin=内置; fi
  ask '本机模型或分词器目录' "$builtin"
  if [[ $answer && $answer != 内置 ]]; then
    tokenizer=$(cd -- "$answer" && pwd -P)
    [[ -f $tokenizer/tokenizer.json && $tokenizer != *,* ]] || fail '目录需包含 tokenizer.json，路径不能含逗号'
    mounts+=(--mount "type=bind,src=$tokenizer,dst=/tokenizer,readonly")
    echo "只读挂载 $tokenizer → /tokenizer"
  elif [[ $model != "$default" ]]; then
    fail '需要对应分词器目录'
  fi
fi
ask '轮数' 1
repeat=$answer
[[ $repeat =~ ^([1-9][0-9]?|100)$ ]] || fail '轮数需为 1–100'
echo "执行顺序 $cases 共 $repeat 轮，目标 $url 模型 $model"
ask '确认执行？输入 y 开始' n
case $answer in y|Y|yes) ;; *) echo 已取消; exit 2 ;; esac
[[ -t 0 || $stdin_key == yes ]] || fail '请使用交互终端或 --key-stdin'
unset bench_key
printf 'API Key（隐藏输入，无鉴权直接回车） '
IFS= read -rs bench_key || fail '未收到密钥行'
echo
mkdir -p -- "$out"
out=$(cd -- "$out" && pwd -P)
[[ $out != *,* ]] || fail '输出路径不能含逗号'
dest=$(mktemp -d "$out/$(date +%Y%m%d-%H%M%S)-XXXXXXXX")
echo "结果目录 $dest"
docker run --rm --network none "$image" verify >"$dest/verify.log"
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
        except (http.client.HTTPException, OSError, ValueError) as error:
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
        print("预检通过", flush=True)
        codes = []
        for index in range(1, repeat + 1):
            folder = output if repeat == 1 else output / ("round-%03d" % index)
            folder.mkdir(exist_ok=True)
            print("第 %d/%d 轮" % (index, repeat), flush=True)
            code = run.run_round(folder, selected, data, model, port, dict(metadata, round=index))
            codes.append(code)
            run.write(output / "rounds.json", {"requested": repeat, "exit_codes": codes})
            if code == 1:
                break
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
  --entrypoint python3 "$image" /relay/helper.py relay "$url" &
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
  --entrypoint python3 "$image" -u /relay/helper.py run "$cases" "$model" "$repeat" "$url" "$image" \
  2>&1 | tee "$dest/console.log" || status=$?
echo "退出码 $status 结果目录 $dest"
exit "$status"
