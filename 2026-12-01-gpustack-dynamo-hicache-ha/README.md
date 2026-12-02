# 从 KV Cache 复用到 P/D 分离：GPUStack 实验手册

本手册对应文章《从 KV Cache 复用到 P/D 分离：大模型多节点推理与故障恢复实践》。通过 GPUStack 管理实验性自定义 provider 和模型部署，依次验证 Dynamo 缓存感知路由、SGLang HiCache、Mooncake Store 跨节点共享、实例恢复及 P/D 分离。

实验使用 GPUStack Docker Worker、自定义 provider、模型 YAML 和 CPU 入口转发服务；不是 GPUStack 开箱即用的一键方案。`templates/` 均为 GPUStack 配置，不是 Kubernetes Deployment。样例中的地址、Worker、路径和镜像需要按环境填写；不要提交包含实际环境信息或凭据的配置。

## 1. 硬件与镜像

- 两个可互通的 A100 Worker，基础实验每节点一张 GPU；2P1D 在节点 A 使用一张、节点 B 使用两张 GPU。模型权重须在各 Worker 的同一路径可读。
- Qwen3-8B；实验版本为 Dynamo 1.6.2、SGLang 0.5.21、Mooncake 0.3.14。Dynamo SGLang runtime 镜像需包含 `etcd`、`mooncake_master`、Mooncake Python 包和 NIXL；镜像标签和节点本地模型路径按实际环境填写。
- 实验使用 TCP；相同 namespace、模型名称和缓存块大小的组件需能访问同一 etcd。动态端口需要跨节点互通，GPUStack Worker 与控制面保持连接。

## 2. 测试工具

Python 3.9+（脚本仅用标准库）、curl、Docker、GPUStack 界面。配置通过 GPUStack UI 导入；故障实验在实验 Store 所在节点使用 `docker pause/unpause`。本手册使用三个独立测试脚本：

- `scripts/10-compare-routing.py`：KV Router 与轮询对照。
- `scripts/09-verify-cache.py`：跨实例定向写入及读取，支持聚合和 P/D 两种模式。
- `scripts/11-verify-store-fault.py`：交互式 Store 暂停、恢复及复用验证。

## 3. 测试数据集

验证脚本自行生成带随机标记的中文重复前缀，无需下载数据集。每组先定向预热，再发送相同前缀；对照实验使用不同前缀并随机交错执行。本文数据来自 Qwen3-8B 的功能验证，不是通用性能基准。

## 4. 起服务

### 4.1 准备参数

```bash
git clone https://github.com/weetime/runbooks.git
cd runbooks/2026-12-01-gpustack-dynamo-hicache-ha
cp values.example values.local
# 编辑 values.local，填入 Worker、模型和镜像；动态服务端口创建后再补入
```

`values.example` 的域名、路径和端口仅为示例。`scripts/render.py` 只渲染一个指定模板，需要该模板用到的参数全部填写；不执行 shell，也不修改 GPUStack：

```bash
python3 scripts/render.py 01-dynamo-provider.yaml --values values.local --output rendered/01-dynamo-provider.yaml
```

渲染后的文件位于本地 `rendered/`。若节点名、路径或其他值包含空格，请手工修改模板；渲染器只接受无空格的地址、路径和镜像字符。`values.local` 和 `rendered/` 已在本目录的 `.gitignore` 中排除。

### 4.2 基础聚合模式

1. 在 GPUStack **KV Cache → Manage Providers** 导出或保留当前 provider 列表，将渲染后的 `01-dynamo-provider.yaml` 条目合并到列表，再导入。不要用单个实验条目覆盖现有目录。创建 Dynamo Frontend 服务，记录其 Frontend 和 etcd 地址。
2. 在 `values.local` 填写 `ETCD_HOST/PORT` 和 `FRONTEND_HOST/PORT`。渲染 `00-aggregated-workers.yaml`，通过 **Deployments → Deploy Model → YAML File** 导入；确认两个实例 Running。模板的 `hicache-lab` namespace 必须与 Frontend 相同。
3. 渲染并导入 `03-entry.yaml`，在 **Routes** 中创建模型路由，目标选择入口模型；Playground 选择该路由发送请求。入口将模型名映射为 `Qwen3-8B`。

```bash
python3 scripts/render.py 00-aggregated-workers.yaml --values values.local --output rendered/00-aggregated-workers.yaml
python3 scripts/render.py 03-entry.yaml --values values.local --output rendered/03-entry.yaml
```

路由对照和请求迁移：合并 `08-routing-comparison-providers.yaml` 到现有 provider 列表，创建实验 KV/轮询 Frontend；它们与基础模型连接同一 etcd 和 `hicache-lab` namespace。KV Frontend 配有 `--migration-limit 2`。

### 4.3 聚合模式 + Mooncake 共享缓存

合并 `02-mooncake-provider.yaml`，通过 **KV Cache → Add Cache Service** 创建独立 Master 和 Store，记录 Master 地址。填写 `MOONCAKE_MASTER_HOST/PORT` 及两个 Worker 可互访地址，渲染 `09-mooncake-workers.yaml` 并导入。为避免占用相同 GPU，先将上一组聚合模型副本缩为 0，再创建这组模型；两个客户端的 `global_segment_size` 为 0，共享容量由独立 Store 提供。

```bash
python3 scripts/render.py 02-mooncake-provider.yaml --values values.local --output rendered/02-mooncake-provider.yaml
python3 scripts/render.py 09-mooncake-workers.yaml --values values.local --output rendered/09-mooncake-workers.yaml
```

### 4.4 共享池感知路由

独立创建事件型 Master/Store 与 Frontend：合并 `06-shared-aware-providers.yaml`，先创建 Mooncake Events Store，记录 Master 的 RPC 和事件端口，再填写 `MOONCAKE_MASTER_*`、`MOONCAKE_EVENT_*`，创建 Dynamo Shared Cache Router。渲染并导入 `07-shared-aware-workers.yaml`。这组实例使用独立 namespace `solution-shared-aware-v2`，切换前释放上一组占用的 GPU。Master、Router 和两个模型的事件端点、模型名 `Qwen3-8B`、块大小 16 保持一致。

### 4.5 P/D 分离与 2P1D

缩容上一组推理实例；合并并创建 `04-pd-frontend-provider.yaml`，其 namespace 为 `pd-lab`。渲染导入 `05-2p1d-workers.yaml`，在两个节点分别创建 Prefill A、Prefill B，并在 B 的另一张 GPU 创建 Decode。两个 Prefill 连接同一 Mooncake Master；P/D 使用 NIXL/UCX。服务全部 Running 后，可访问 Frontend 的 `/health` 查看服务发现信息：`instances` 中的 `prefill.generate` 是 Prefill，`backend.generate` 是 Decode；按 `transport.tcp` 地址对应 Worker，记录整数格式的 `instance_id`。聚合模式以 `backend.generate` 为准。

```bash
curl -s http://FRONTEND_HOST:PORT/health
```

若只复现不接 Mooncake 的 1P1D，保留一个 Prefill 和 Decode，并删除 Prefill 的 `--hicache-storage-backend mooncake` 与 `--hicache-storage-backend-extra-config` 两项及其参数。以上 2P1D 中一个 Prefill 与 Decode 同机，另一个 Prefill 与 Decode 跨节点。

## 5. 测试命令

以下地址为 Dynamo Frontend 可访问地址；实例 ID 在重建后会变化。下方 `WORKER_A_ID` 等参数替换为 `/health` 返回的整数 ID。

### 缓存感知路由对照

```bash
python3 scripts/10-compare-routing.py --kv http://KV_HOST:PORT --rr http://RR_HOST:PORT --worker-a WORKER_A_ID --worker-b WORKER_B_ID
```

脚本定向预热后不指定目标，分别统计落点、`reused_tokens` 与 `prompt_tokens`。本次实验：KV 20/20、59,760/59,940；轮询 6/20、18,144/60,060。

### 跨节点共享与 2P1D

```bash
# 聚合模式；反向验证时交换 writer 和 reader
python3 scripts/09-verify-cache.py --frontend http://FRONTEND_HOST:PORT --writer WRITER_ID --reader READER_ID
# P/D 模式额外指定 Decode
python3 scripts/09-verify-cache.py --frontend http://FRONTEND_HOST:PORT --writer PREFILL_A_ID --reader PREFILL_B_ID --decode DECODE_ID
```

检查返回的实际实例 ID、`prompt_tokens`、`cached_tokens`，并在读端 GPUStack 实例日志搜索 `HiCache prefetch success`。示例默认等待 8 秒，实际结果受异步写入、块大小和前缀影响。

### Store 暂停与恢复

```bash
python3 scripts/11-verify-store-fault.py --frontend http://FRONTEND_HOST:PORT --worker-a WORKER_A_ID --worker-b WORKER_B_ID
```

脚本提示时，在另一个终端对**独立实验 Store 容器**执行 `docker pause CONTAINER_NAME`；等待约 25 秒后回到脚本继续。再次提示时执行 `docker unpause CONTAINER_NAME`，并确认容器恢复，然后继续双向测试。Master 与两个 SGLang 客户端继续运行。

### 共享池事件指标

```bash
curl -s http://FRONTEND_HOST:PORT/metrics | grep -E 'router_shared_cache_hit_rate|router_shared_cache_beyond_blocks|dynamo_router_shared_cache_errors_total'
```

对比请求前后的计数；`*_sum` / `*_count` 是 histogram 聚合值。端口、event backend ID、模型名和块大小需要匹配。

### 实例移除与请求迁移

在聚合模式下通过 **Instance List → Delete (Recreate)** 移除一个推理实例，通过 Playground 验证新请求；重新创建后检查两个实例的注册状态。生成中迁移使用 `--migration-limit 2` 的 Frontend，观察流输出和 Dynamo 路由日志，并与相同输入的完整输出对照。

## 6. 判据与复算

- 缓存感知：对照请求实际实例等于预热实例；复用率为 `sum(reused_tokens) / sum(prompt_tokens)`。
- 本地 CPU 层：固定实例发送 A→B→A，结合 `host_hit` 与 `load_back_tokens_total` 的前后差值判断回填；本次回填 2,832 token。
- Mooncake：在同一共享池中验证 A→B 与 B→A；本次正常基线 3/4 次读端非零命中，故障恢复后双向各一次命中 2,416 token。
- 2P1D：核对每次响应实际 Prefill/Decode ID、`cached_tokens` 和读端预取日志；本次双向 6 组有 5 组非零命中，所有请求完成。
- 实例恢复：记录受控删除前后可用实例与请求结果；迁移需对比生成流和路由日志。

## 7. 已知坑

- 同一台节点上的实例不能复用同一个系统端口、KV 事件端口或 bootstrap 端口；实验配置已经为 2P1D 分配不同端口。模型被重建后实例 ID 会变化。
- 导入 provider 要先合并原目录；服务地址由运行环境分配，应在创建后回填。Mooncake 客户端 `global_segment_size: 0` 用于独立容量的故障测试；容量应按实际拓扑配置。
- 入口服务是本实验的接口适配层。实际部署前检查 GPUStack 版本、路由能力及自定义模型资源设置。
- 本次验证单个实例受控移除、Store 进程暂停以及 TCP 链路；控制面采用单节点。生产使用需要另行评估网络、控制面、容量与性能。
