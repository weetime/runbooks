# Qwen4-35B-A3B W4A8C8 · 单机 910B4-1

一台服务器，8 张昇腾 910B4-1，每卡 64 GiB。使用 [Eco-Tech W4A8C8 权重](https://www.modelscope.cn/models/Eco-Tech/Qwen4-35B-A3B-w4a8c8) 和 vLLM Ascend Nightly 0.35。两种拓扑共用本机入口 `http://127.0.0.1:18510/v1/chat/completions`，每次运行一套。

| 拓扑 | 物理卡 | 后端 HTTP 端口 | 请求路径 |
|---|---|---|---|
| 8 副本 | 0–7 | 18440–18447 | Router 选择一个副本完成预填充与解码 |
| 4P4D | 0–3 | 18347–18350 | Prefill 生成 KV Cache |
| 4P4D | 4–7 | 18351–18354 | Decode 通过 MooncakeConnectorV2 接收 KV Cache 并生成输出 |

## 环境准备

在宿主机上进入本目录，使用具备 containerd 和 NPU 访问权限的 Bash 会话。保留 [cluster.sh](cluster.sh)、[serve.sh](serve.sh) 和 [mix.py](mix.py) 三个文件。启动脚本使用 nerdctl、ctr、ss 和 curl。容器采用 host 网络，挂载本机昇腾驱动和模型目录。

先确认八张卡均可用。在 Kubernetes 节点上同时核对调度分配和设备进程。以下命令使用实验节点本机的 context，按实际环境调整。

```bash
hostname
kubectl --context kubernetes-admin@cluster.local describe node "$(hostname)"
npu-smi info
ip -br addr
lscpu -e=CPU,NODE
```

将示例地址、网卡和权重路径替换为实际值。CPU 亲和性按物理卡 0 至 7 排列，下面是实验机的 192 核布局。其他机型按本机 NUMA 拓扑调整八组 CPU 范围。

```bash
export NODE_IP=192.0.2.10 NIC=eth0
export MODEL=/data/share/models/Eco-Tech/Qwen4-35B-A3B-w4a8c8
export NS=k8s.io
export CPU_SETS="144-167 168-191 96-119 120-143 0-23 24-47 48-71 72-95"
test -s "$MODEL/config.json"
ctr -n "$NS" images ls | grep 'quay.io/ascend/vllm-ascend'
```

启动脚本按下列标签和摘要校验本地镜像。Nightly 标签会移动，使用已归档的实验镜像时，可将其标记为下列名称。

```text
quay.io/ascend/vllm-ascend:nightly-releases-v0.35.0rc
sha256:2906e38940bf6d24b8f555ea3d7b56229424b4652bfdce5667d032ab4b08c380
```

每个容器只挂载一张物理卡，容器内统一使用 `ASCEND_RT_VISIBLE_DEVICES=0`。各实例使用 TP1、DP1、PP1，开启专家并行、前缀缓存和异步调度。MTP 每轮起草 3 个 token。Engram 权重卸载至 CPU。以下为定长推理主测配方，长会话回访实验另用的 512 GiB 主机 KV 缓存未启用。

| 每实例参数 | 值 |
|---|---|
| 模型服务名 | `Qwen4-35B-A3B-C8` |
| 最大上下文 | 135,168 token |
| 每批 token 上限 | 8,192 |
| 最大序列数 | 64 |
| 显存利用率参数 | 0.9 |
| KV block 启动参数 | 2,048 token |

## 8 副本

在宿主机执行。脚本启动 8 个独立实例，等待各实例的 `/v1/models` 返回目标模型名后，再启动 [本地路由](mix.py)。路由优先选择在途请求最少的实例，并列时轮转，支持流式响应。

```bash
bash cluster.sh replicas start
bash cluster.sh replicas check
```

每个副本启用分块预填充，图模式为 `FULL_DECODE_ONLY`。实验中引擎为满足 Mamba 与 Attention 的页对齐要求，将实际 KV block 调整为 4,096 token。可用以下命令核对首个副本。

```bash
nerdctl -n "$NS" logs qwen4-c8-replicas-0 2>&1 | grep -E 'kv lcm block sizes|FULL_DECODE_ONLY'
```

切换到 4P4D 前，先停止新请求并等待现有请求完成，再执行以下命令。

```bash
bash cluster.sh replicas stop
npu-smi info
```

## 4P4D

在宿主机执行。脚本按 0、4、1、5、2、6、3、7 的顺序交替启动 P 和 D 实例，全部就绪后启动镜像内置的 PD Router。

```bash
bash cluster.sh pd start
bash cluster.sh pd check
```

### Prefill 与 Decode

两端使用相同的 `BLHNC` KV 布局，实际 KV block 为 2,048 token。完整参数见 [serve.sh](serve.sh) 中的 `prefill` 和 `decode` 分支。

| 角色 | KV 角色 | 执行模式 | KV 端口 |
|---|---|---|---|
| Prefill | `kv_producer` | Eager | 33470、33480、33490、33500 |
| Decode | `kv_consumer` | `FULL_DECODE_ONLY` | 33510、33520、33530、33540 |

### Router

[cluster.sh](cluster.sh) 调用镜像内的 `examples/disaggregated_prefill_v1/load_balance_proxy_server_example.py`，向路由器分别注册四个 P 和四个 D。客户端只向 18510 发请求。以下命令可分别查看首个 P、首个 D 和路由日志。

```bash
nerdctl -n "$NS" logs --tail 50 qwen4-c8-pd-0
nerdctl -n "$NS" logs --tail 50 qwen4-c8-pd-4
nerdctl -n "$NS" logs --tail 50 qwen4-c8-pd-router
```

## 验证与停止

任选一种拓扑启动后，在同一台宿主机上发送单条请求。确认返回的模型名、回答内容和结束原因。

```bash
curl --noproxy '*' -fsS http://127.0.0.1:18510/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{
    "model": "Qwen4-35B-A3B-C8",
    "messages": [{"role":"user","content":"只回答 8 加 9 的结果。"}],
    "temperature": 0,
    "max_tokens": 32,
    "chat_template_kwargs": {"enable_thinking": false}
  }'
```

停止服务前先排空请求。脚本先停路由，再按本目录 `.run/` 中记录的容器 ID 停止并移除后端。保留该目录直至清理完成。若中途启动失败，检查对应实例日志，再用同一拓扑的停止命令清理已启动的容器。

```bash
# 4P4D
bash cluster.sh pd stop
# 8 副本使用 bash cluster.sh replicas stop
```

两套方案共用 18510、19345–19352、29450–29520（步长 10）和 HCCL 端口范围 62400–63199。若启动时报端口占用，先检查上一套服务是否已退出。
