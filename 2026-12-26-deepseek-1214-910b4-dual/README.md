# DeepSeek-V4.1-Flash-1214 W4A8 双机部署配方

## 1. 硬件与镜像

两台昇腾 910B4-1，每台 8 卡。A 和 B 共用同一组设备，切换前先停掉现有服务。只想看环境变量和完整 vLLM 参数时，直接打开 [vllm-commands.md](vllm-commands.md)。

| 配置 | A 双副本 | B 预填充 P | B 解码 D |
|---|---|---|---|
| 节点 | .15 和 .19 各一个独立实例 | .15 | .19 |
| 每批 token 上限 | 4096 | 4096 | 400 |
| 最大序列数 | 32 | 16 | 32 |
| 前缀缓存 | 开 | 开 | 关 |
| 执行与调度 | FULL_DECODE_ONLY | enforce-eager | FULL_DECODE_ONLY、异步调度、重计算调度 |
| MooncakeHybridConnector | 无 | kv_producer，30000，ID 0 | kv_consumer，30100，ID 1 |

每个实例均为 TP8、DP1、EP 开启、MRV2、DSpark 5，最大上下文 1,048,576，block size 128，显存利用率 0.90。A 和 D 的 speculative-config 中 enforce_eager 仅作用于推测解码。主矩阵开启 Engram 权重 CPU 卸载，关闭 KV Cache CPU 卸载。P 到 D 的 KV 传输由 [P.json](engine/P.json) 和 [D.json](engine/D.json) 配置。

- 两机 containerd 的 ds1214 命名空间均需 `quay.io/ascend/vllm-ascend:v0.35.0rc1`，启动器核对摘要 `sha256:5e043eb84ab423dfaec5deb437bd3fa9d254a7278c2f466250f36fab60a3358f`。

- A 在节点一额外使用支持 v3 配置的 ARM64 Envoy 镜像，需包含 /usr/local/bin/envoy。镜像均须预先导入，启动使用 --pull never。
- 两台专用 Linux 主机均需 root 权限、Ascend 驱动及八张空闲卡。主矩阵启动前每台要求 MemAvailable 至少 462 GiB，另检查四个 NUMA 域的连续空闲页。详见 [内存检查](engine/repair/host_memory.py)。

## 2. 测试工具

准备 Bash、Python 3、containerd、nerdctl、ctr、npu-smi、ip、ss、curl、jq、GNU coreutils。接入 Kubernetes 的机器还需 kubectl 读取资源分配。所有服务由 nerdctl 启动。本文提供单请求功能验证，离线检查运行 `python3 check.py`。

## 3. 测试数据集

两端使用相同的 DeepSeek-V4.1-Flash-1214 W4A8 权重，检查器按 quant_model_weights.safetensors.index.json 引用的 83 个分片校验。请求使用固定短提示，无需外部数据集。仓库不含权重、压测请求、日志和镜像。

## 4. 起服务

在两台主机的本目录分别执行 `cp config.example.sh config.local.sh`，编辑 [配置](config.example.sh)。FIRST_IP 和 SECOND_IP 填两端互通的 IPv4 地址，NODE_INDEX 分别填 1、2，MODEL_DIR 填本机权重绝对路径。A 在节点一设置 ENVOY_IMAGE 和 ENVOY_NS。KUBE_CONTEXT 填本机有效上下文，仅独占且未接入 Kubernetes 的机器填 standalone。两个引擎监听内网 18661，P、D 连接器端口为 30000、30100。通信网络应限制在可信节点内。

### 两机启动

两台都选同一个 arm。A 启动双副本，B 自动将节点一设为 P、节点二设为 D。两台都要独占本机八卡。以下命令保留当前 shell 的 arm 和 run 变量供后续使用。

```bash
source ./config.local.sh
base=$PWD
arm=A  # 1P1D 改为 B
src="$base/engine"
run=$(mktemp -d "/var/tmp/ds1214-${arm}.XXXXXXXX")
cp -R "$src/." "$run/" && cd "$run" || exit 1
echo "$run"
sha256sum -c recipe.sha || exit 1
nohup bash launch.sh "$arm" >guard.log 2>&1 </dev/null &
echo $! >guard.pid
tail -f guard.log
```

记下每台的运行目录。Ctrl+C 退出日志跟踪。生成 .cid 后用 `nerdctl -n ds1214 logs -f "$(cat "$arm.cid")"` 查看模型加载进度。保留后台守护进程，退出会触发容器停止。

[launch.sh](engine/launch.sh) 使用 host 网络和 IPC、SYS_NICE、无限 memlock，挂载设备及驱动，调用 [serve.sh](engine/serve.sh)。启动及运行期间持续核对 npu-smi 和所配置的 Kubernetes 上下文（standalone 跳过此项），后者仅用于只读检查 NPU 分配。监控失败可能触发停机。

可在后台启动前单独执行 `bash launch.sh "$arm" preflight`。预检会尝试释放模型文件的干净页缓存。加载期间脚本按本机 NUMA 拓扑绑定工作进程，连续内存不足时默认退出，显式设置 ALLOW_COMPACT=1 后才允许对主机执行 NUMA 内存规整。迁移主机时需重新核对地址、NUMA、设备路径及内存阈值。

### 只在节点一启动入口

两端 /health 都就绪后，保持 arm 与上一步一致。入口脚本按实测参数重新整理，启动前会检查两个后端。

```bash
cd "$base"
bash gateway/start.sh "$arm"
```

A 用 [Envoy](gateway/envoy.yaml) 轮询两个完整实例。共享文档实验中的缓存感知路由属于单独场景。B 默认使用关闭后端连接复用的代理，对应 8K、32K 和混合负载补测。复现 128K C1、C4 原始测试时，改用 `bash gateway/start.sh B upstream`。两种代理均为单 worker，参数 --max-retries 1。完整入口命令见 [start.sh](gateway/start.sh)。

## 5. 测试命令

在节点一执行。

```bash
curl --noproxy '*' -fsS http://127.0.0.1:18662/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{"model":"deepseek-v4.1-flash-1214","messages":[{"role":"user","content":"只回答 42"}],"chat_template_kwargs":{"thinking":false},"temperature":0,"max_tokens":32,"stream":false}' | jq .
```

## 6. 判据与复算

确认响应包含 choices[0].message.content。1P1D 验证时同时查看 P、D 日志，确认两端都收到了请求。

在 A 模式下连续发起多次请求并查看 Envoy 日志，确认两个后端均收到请求。若另行统计整窗输出吞吐，用全部成功请求的输出 token 数之和除以首个请求发出至最后一个请求完成的秒数。单次功能验证不用于复算文章的并发吞吐。

## 7. 已知坑

- [绑核逻辑](engine/repair/pin_workers.py) 按 8 张卡的 PCI 顺序和 NUMA 分布 3、3、2、2、0、0、1、1 编写。更换硬件时先核对映射，修改脚本后需同步更新 recipe.sha。
- 引擎启动使用 host 网络和 IPC，模型开启 trust-remote-code。仅使用可信权重和镜像。网关绑定到节点一的回环地址。
- 运行目录必须为新目录。若出现内存、设备或端口检查错误，先查看 guard.log。入口和后端使用相同端口组合，切换拓扑前先停旧服务。

### 停止与切换

先在节点一停止入口。若更换了 shell，先重新加载 config.local.sh，并恢复实际的 arm 和本机 run 变量。

```bash
case "$arm" in
 A) nerdctl -n "$ENVOY_NS" stop ds1214-entry-a && nerdctl -n "$ENVOY_NS" rm ds1214-entry-a ;;
 B) nerdctl -n ds1214 stop ds1214-entry-b && nerdctl -n ds1214 rm ds1214-entry-b ;;
esac
```

再在两台主机各自的运行目录停止引擎。守护进程读取 stop 后调用 nerdctl stop。确认已退出再删除对应容器。

```bash
cd "${run:?}" || exit 1
cid=$(cat "${arm:?}.cid") || exit 1
touch stop
for i in {1..90}; do
  [ "$(nerdctl -n ds1214 inspect -f '{{.State.Running}}' "$cid")" = false ] && break
  sleep 2
done
nerdctl -n ds1214 logs "$cid" >"$arm.final.log" 2>&1
if [ "$(nerdctl -n ds1214 inspect -f '{{.State.Running}}' "$cid")" = false ]; then
  nerdctl -n ds1214 rm "$cid"
fi
npu-smi info
if [[ $KUBE_CONTEXT != standalone ]]; then
  kubectl --context "$KUBE_CONTEXT" get pods -A -o wide
fi
```

切换拓扑时从第 4 节重新创建运行目录，保留旧目录用于查日志。

### 可选实验 · KV Cache CPU Offload

第 4 节将两机 src 同时换成下表目录。其余步骤相同。各目录包含独立的内存检查和连接器参数。

| src 相对 $base 的路径 | 适用拓扑 | KV Cache 主机内存预算 |
|---|---|---|
| optional/cpu64 | A 或 B | A 每台 64 GiB，B 仅 P 端 64 GiB，D 端保持原配置 |
| optional/cpu128 | A | 每台 128 GiB，用于 Agent 会话恢复和容量实验 |
| optional/cpu256 | A | 每台 256 GiB，用于容量实验 |

B 的 P 端通过 MultiConnector 组合 MooncakeHybridConnector 和 OffloadingConnector。预算为 KV Cache 专用，另需为 Engram、加载权重和操作系统预留内存。
