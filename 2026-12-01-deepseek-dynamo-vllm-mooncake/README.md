# DeepSeek-V4.1-Flash-1017 多实例部署：vLLM 与 Mooncake 共享 KV Cache

本文配套功能实验：两个节点各运行一个 DeepSeek-V4.1-Flash-1017 TP8 实例，由 Dynamo Frontend 路由，vLLM MooncakeStoreConnector 读写独立的 Mooncake Store。实验中 GPUStack 管理 Frontend、Mooncake 服务及 Playground 入口；DeepSeek 推理实例实际使用 Kubernetes Pod。脚本和模板反映该混合部署方式。

## 1. 硬件与镜像

两台 A100 节点，每节点 8 张 GPU 和可读取的同版本 DeepSeek 模型权重。实验每个 Pod 请求 8 CPU、192 GiB 内存及 8 GPU，上限为 32 CPU、512 GiB 和 8 GPU；TP8，最大上下文 8192，Engram CPU offload。

实验使用适配 A100 的自定义 DeepSeek vLLM 镜像，vLLM 记录为 `0.1.dev1+g29e66dad4`，镜像中安装 Dynamo 1.6.2、Mooncake 0.3.14。此镜像来源于预先适配的内部基础镜像，模板无法从公开镜像直接构建出同等能力；需要自行准备适配镜像，并确认模型权重、tokenizer 与镜像兼容。GPUStack 自定义 provider 使用包含 etcd 和 Mooncake 可执行组件的 runtime 镜像。

## 2. 测试工具

GPUStack、Kubernetes、Python 3.9+ 和 curl。`scripts/verify-shared-prefix.py` 使用 OpenAI 兼容 completion API，定向请求并输出实际实例、输入 token、缓存 token 和生成文本；`scripts/render.py` 用示例参数渲染配置模板。

## 3. 测试数据集

脚本每组生成独立随机标记与相同长度的英文重复前缀，写入后等待 8 秒，再定向发送给另一个实例。无需下载数据集。

## 4. 起服务

```bash
git clone https://github.com/weetime/runbooks.git
cd runbooks/2026-12-01-deepseek-dynamo-vllm-mooncake
cp values.example values.local
# 按实际环境填写模型路径、镜像、Worker、节点和服务地址
python3 scripts/render.py 01-deepseek-workers.yaml --values values.local --output rendered/01-deepseek-workers.yaml
```

`values.example` 仅为占位示例。参数文件与渲染结果已被 `.gitignore` 排除。provider 模板 `02-dynamo-frontend-provider.yaml`、`03-mooncake-provider.yaml` 通过 GPUStack **KV Cache → Manage Providers** 合并到已有 provider 列表，再分别创建服务；Frontend 和 worker 使用同一 etcd 与 `deepseek-mooncake-smoke` namespace。Mooncake Master 地址写入 `MOONCAKE_HOST/PORT`，Frontend 地址写入 `FRONTEND_HOST/PORT`。

实验 Frontend 运行时需要能够读取 DeepSeek 模型元数据；当时通过将元数据复制到 Frontend 容器进行验证。该临时方式不提供持久化重建能力。生产化复现需自行为 Frontend 提供稳定的模型元数据挂载或服务，并核验 Dynamo 版本支持；本手册未验证特定持久化实现。

`01-deepseek-workers.yaml` 包含 Mooncake ConfigMap 和两个 Kubernetes Pod。替换参数后在目标 Kubernetes 集群的 `dynamo-mooncake-lab` 命名空间中创建；注意 hostNetwork、hostIPC、hostPath 和每节点 8 GPU 的资源要求。该命名空间需要预先创建，节点应允许镜像拉取和模型目录访问。实际实验使用本地镜像；模板采用 `IfNotPresent`，可按镜像分发方式调整。

```bash
kubectl apply -f rendered/01-deepseek-workers.yaml
kubectl -n dynamo-mooncake-lab get pods -o wide
```

`04-gpustack-entry.yaml` 是实验中的 CPU 接口适配模型：填入 Frontend 地址后，通过 GPUStack Deployments YAML 导入；在 Routes 将模型路由指向入口，Playground 使用该路由。入口的模型源路径是 GPUStack 自定义模型所需字段，不是 DeepSeek 推理权重加载路径。

## 5. 测试命令

Frontend 的 `/health` 返回发现的 `backend.generate` 实例及 `instance_id`；结合节点地址区分两个 worker，重建后 ID 会变化。

```bash
curl -s http://FRONTEND_HOST:PORT/health
python3 scripts/verify-shared-prefix.py --frontend http://FRONTEND_HOST:PORT --worker-a WORKER_A_ID --worker-b WORKER_B_ID
```

对每个新前缀，writer 和 reader 应命中指定的不同实例。记录 `prompt_tokens`、`cached_tokens` 和输出，并结合两侧 Pod 日志中的 `load_get` 判断跨节点读取。使用 GPUStack Playground 可验证入口与基础对话链路。

### 同一文档、不同问题的跨节点补测

共享缓存模式下，使用 Dynamo Frontend 的 `/health` 获取两个 `backend.generate` 实例 ID，指定写入和读取落在不同节点。脚本生成 30 份合成长文档，每份文档的写入问题和读取问题不同；先写入全部文档并等待异步写入，再逐条跨节点读取：

```bash
python3 scripts/benchmark-different-questions.py \
  --frontend http://FRONTEND_HOST:PORT --data-dir rag-results \
  --mode shared --writer WRITER_ID --reader READER_ID
```

在同一读取节点关闭 Mooncake Connector 并重建实例，保留 `rag-results` 和其中的 `dataset.json`，获取新的实例 ID 后运行基线：

```bash
python3 scripts/benchmark-different-questions.py \
  --frontend http://FRONTEND_HOST:PORT --data-dir rag-results \
  --mode baseline --reader NEW_READER_ID
```

本次单并发读取中，30 次共享缓存读取全部命中，每次复用 15,872 token；关闭 Connector 后 30 次缓存 token 均为 0。整体 TTFT P50 从 2,201.49 ms 降至 847.90 ms，读取阶段请求吞吐从 0.361 req/s 到 0.679 req/s；读取输入约 15.9K token，输出固定 16 token，计时不包含写入端预热。30 份文档分为三个各 10 份的批次，三个批次共享一次实例启动和同一个 Store。

### GPUStack Benchmarks 并发压测

先在 GPUStack 中为 Dynamo Frontend 建立可访问的模型路由。压测目标选择 **Route (deployment)**；运行器使用目标模型实例所在 Worker 可读的 tokenizer，本实验的入口使用与 DeepSeek-V4.1-Flash-1017 相同的 tokenizer。基线、2 GiB 与 256 GiB 三组均以相同配置创建，切换共享缓存时重建推理实例，并在每组开始前使用独立、空的 Store。

在 **Benchmarks → Add Benchmark** 中选择 **Custom** 和 **Random**，固定随机种子并关闭阶段间种子递增；设置输入文本 16,000 token、输出 16 token，打开 **Shared Prefix**，设置前缀长度 15,000、前缀数量 100、权重 100。**Load Type** 选择 **Concurrency**，以 Manual stages 添加并发 1 和并发 4，每阶段各 100 次请求。此版本的压测器将共享前缀与输入文本拼接，本次服务端统计平均输入为 31,030 token，应确保模型上下文长度足够。

两阶段顺序执行，后一个阶段会重放固定种子的负载，并利用前一阶段已有缓存。分别在 Benchmark 结果中查看成功率、请求数/秒、输出 token/秒、TTFT P50/P95，并结合引擎的外部前缀缓存命中指标及 Mooncake Master 的分配和淘汰指标分析。UI 的总 token/s 包含缓存命中的输入，不应等同于实际重新计算的 token 吞吐。

本次三组各 200/200 请求成功。并发 4 阶段，无 Mooncake 组请求吞吐为 0.744 req/s、TTFT P50 为 4,203.29 ms；2 GiB 组为 0.840 req/s、3,724.27 ms；256 GiB 组为 2.894 req/s、865.06 ms。大缓存池实际分配约 4.58 GiB、无淘汰，两个实例报告的累计外部命中率分别为 26.3% 和 25.5%；2 GiB 池累计淘汰约 7.84 GiB。此结果对应单次两阶段合成负载的缓存预热重放。

### 大容量缓存池与活跃工作集对照

使用 32K 最大上下文、两组独立的 Mooncake Store（例如 2 GiB 和 256 GiB），各组在写入端和读取端接入相同的 Store。先启动两个推理实例，从 Frontend 的 `/health` 获取两个 `backend.generate` 实例 ID。确保读取端在该组测试开始时没有目标前缀的本地缓存；更换 Store 时重建推理实例并重新获取 ID。

以下命令在数据目录生成并保存 100 条约 15.9K token 的不同合成长前缀。先写完全部前缀，等待异步写入，再由另一实例按相同顺序读取；脚本验证实际请求落点并记录首个非空输出延迟、缓存 token 和完成状态。

```bash
python3 scripts/benchmark-mooncake-capacity.py \
  --frontend http://FRONTEND_HOST:PORT --data-dir capacity-results \
  --mode 256g --phase both --writer WRITER_ID --reader READER_ID
```

重建实例并切换到独立的 2 GiB Store，保留相同的数据目录，使用 `--mode 2g` 重复；最后在同一读取节点关闭 `--kv-transfer-config` 重建实例，用相同数据目录和新实例 ID 运行无共享缓存基线：

```bash
python3 scripts/benchmark-mooncake-capacity.py \
  --frontend http://FRONTEND_HOST:PORT --data-dir capacity-results \
  --mode baseline --reader NEW_READER_ID
```

各组结果分别写入 `256g-results.json`、`2g-results.json` 和 `baseline-results.json`。为观察是否发生容量淘汰，在读取前后采集 Store Master 的 `master_allocated_bytes`、`master_total_capacity_bytes` 和 `master_evicted_size_bytes` 指标。使用一批全新缓存池，避免上一次运行的遗留数据影响命中结果。

本次 100 条样本的实际缓存工作集约 3.00 GiB。256 GiB 组读取 100/100 命中，首字延迟 P50 为 751.74 ms、P95 为 856.76 ms；关闭 Mooncake 时分别为 2,152.22 ms、2,233.14 ms，P50 降低 65.07%。2 GiB 组在该顺序重访负载下 0/100 命中，P50 为 2,182.43 ms；读取前累计淘汰约 1.26 GiB。256 GiB 是配置容量而非实际缓存占用。结果基于单并发、合成输入和 TCP，不包含写端预热。

### TCP 共享缓存与重新 Prefill 对照

先启动两实例与独立 Store，确认读取端位于 Store 的另一节点；使用 `/health` 获取 writer 和 reader ID。下列脚本按约 3.9K / 6.8K 两档生成不同前缀，每档 10 组，每个 writer 预热后等待 8 秒，计时 reader 的远程命中和随后本地命中。`first_content_ms` 是从客户端发出请求到收到首个非空输出的时间，预热和等待不计入；客户端经同一网络路径访问 Frontend。

```bash
python3 scripts/benchmark-mooncake.py --frontend http://FRONTEND_HOST:PORT --data-dir benchmark-results --mode shared --writer WRITER_ID --reader READER_ID --count 10
```

保留数据目录，在**同一读取节点**关闭 `--kv-transfer-config` 后重建推理实例，获取新的 reader ID，使用相同 Frontend 和数据目录运行重新 Prefill 对照。重建后先用不属于样本的请求预热模型，再执行：

```bash
python3 scripts/benchmark-mooncake.py --frontend http://FRONTEND_HOST:PORT --data-dir benchmark-results --mode baseline --reader NEW_READER_ID
```

两阶段顺序执行，使用同一批合成输入和固定输出上限 16 token，逐条核对实际落点、输入 token、缓存 token、完成 token 和输出。默认生成的结果包含合成提示词及实例 ID，留在本地；公开前自行检查。该小样本单并发测试用于观察首字延迟，不代表吞吐或生产负载下的结果。

## 6. 判据与复算

实验定向 A→B、B→A 各 5 对：每个 writer 缓存为 0；10 个 reader 均返回 1,280 个缓存 token。两个实例在对应时间窗口记录 `load_get`，失败键和错误数为 0。读取日志尚未与每个外部请求 ID 逐一关联。一对请求的 writer、reader 均返回空文本，因此该对只用于缓存字段观察；简单 1+1 回答由另一次 Playground 请求验证。

TCP 性能对照（单并发、每档 10 组、中位数）：约 3.9K 输入时，重新 Prefill 666.07 ms、远程缓存 457.00 ms、本地缓存 301.97 ms；约 6.8K 输入时分别为 1048.09、588.84 和 440.42 ms。远程缓存相比重新 Prefill 的首字延迟分别降低 31.39% 和 43.82%。Store 为另一节点上的 2 GiB 主机内存池，未启用磁盘层；不包含写端预热与等待时间。

## 7. 已知坑

- 不要将 MooncakeStoreConnector 的跨请求共享缓存与 P/D 阶段间 KV 传输混为一谈；前述共享缓存实验使用两个聚合实例；后续拓扑补测单独验证 P/D 分离。
- 首次配置因 `expandable_segments:True` 与 MooncakeStoreConnector 不兼容而退出；实验最终未启用该设置。
- 独立 Master 的 admin 端口需要按环境避让；实际参数可参见 provider 模板。节点、网络与资源限制必须符合本地集群设置。
- 本文 DeepSeek 实验使用 vLLM；SGLang 与该模型的组合需要单独验证。Frontend 元数据持久化与面向生产的完整镜像构建也需要按目标环境完成。

## 8. 双节点拓扑补测与缓存事件兼容性

补测将每个推理实例的 GPU KV Cache 限为每卡 4 GiB，以形成可控的缓存容量压力。比较 Dynamo 缓存感知路由、接入 Mooncake Store 的双副本，以及 NIXL/TCP 1P1D。限额为实验设置，不是整卡默认配置。Mooncake Store 和 P/D 阶段间传输是独立链路。

本次定制 vLLM 镜像缺少 Dynamo 期望的 `get_kv_cache_group_metadata` 方法。前端回退到 32-token 块，而引擎主 MLA 缓存组使用 128-token 块，路由索引出现父块缺失。`scripts/vllm-cache-group-metadata-compat.patch` 是针对本次镜像内部结构的**实验适配补丁**；它读取该引擎调度器的实际缓存组及块大小。不要将该补丁视为通用 vLLM 配置，使用前应核对镜像源码、补丁适用性和实际缓存组，再通过本地镜像构建或可控文件挂载应用。

本次验证所用原始 `vllm/v1/engine/core.py` 的 SHA-256 为 `47c26f2e3f8432c0463d60ccf80935aa6cfed1c68a97266759afddb0e6ff9388`。可基于已有镜像创建临时容器，在副本中应用补丁并提交为新镜像；基础镜像需要已适配 DeepSeek 和 A100，验证 1P1D 时还需要包含兼容的 NIXL 依赖：

```bash
docker create --name deepseek-compat your-deepseek-dynamo-vllm:tag
docker cp deepseek-compat:/usr/local/lib/python3.12/dist-packages/vllm/v1/engine/core.py /tmp/deepseek-core.py
sha256sum /tmp/deepseek-core.py
patch /tmp/deepseek-core.py < scripts/vllm-cache-group-metadata-compat.patch
docker cp /tmp/deepseek-core.py deepseek-compat:/usr/local/lib/python3.12/dist-packages/vllm/v1/engine/core.py
docker commit deepseek-compat your-deepseek-dynamo-vllm:kv-metadata
docker rm deepseek-compat
```

仅在原始文件哈希与上述值一致时应用补丁。两节点分别准备新镜像后，可在 GPUStack 或 Kubernetes 实验配置中引用，不修改正在服务的容器。

推理实例启用 KV 事件并保持相同的哈希种子，显式设置 `--block-size 128` 后，检查 Frontend 的 `dynamo_frontend_model_kv_cache_block_size`、`dynamo_component_router_kv_best_eligible_cached_prefix_tokens_total` 与引擎 `cached_tokens`；通过先定向预热一个实例、再让路由器为相同前缀的请求选择实例来验证。块大小需要以实际模型缓存组为准，不应对其他模型直接照搬。

共享池应分别检查写入、外部命中及批量读取，而不是把所有本地缓存命中都计为 Mooncake 收益。本次 3 组定向跨实例读取均复用 15,872 token；受控的大工作集和热点随机负载未观察到共享池读取，不能根据这两组的性能变化归因共享缓存。

本次使用 GPUStack Benchmarks 的固定种子、并发 4 / 8。大工作集每档目标 300 请求、重复两个种子；热点工作集每档目标 200 请求；长输出每档目标 100 请求。第二轮共享缓存并发 4 的结果统计 299 个成功请求，1P1D 长输出并发 8 统计 99 个成功请求；两档统计错误数均为 0，日志出现未关闭连接提示，少计原因尚未确定。故障测试中单实例退出后 48 个新请求均成功，实例恢复后重新注册；未测试中断中的请求续写。

## 8. 1P1D：Prefill / Decode 分离部署

`templates/05-deepseek-1p1d.yaml` 提供两个 Kubernetes Pod：节点 A 为 TP8 Prefill（`kv_producer`），节点 B 为 TP8 Decode（`kv_consumer`），使用 NIXL/UCX TCP 传输 KV。`templates/06-dynamo-pd-frontend-provider.yaml` 是 GPUStack Dynamo Frontend provider，使用 KV 感知路由；三个组件通过相同 etcd 和 `deepseek-pd-lab` 发现命名空间通信。这里的 KV 阶段传输不要求 Mooncake Store。

模板从实验 Pod 整理，保留 32K 上下文、128-token block、每 GPU 4 GiB KV 限额、TP8 和 Engram CPU offload 等压测参数。节点需有 8 张可调度 GPU、可读取模型的宿主机路径和具备 NIXL 1.3.2 及 DeepSeek/A100 适配的镜像；Frontend 需能访问模型元数据。GPU KV 限额用于本次受控实验，不代表推荐生产配置。

实测通过 ConfigMap 挂载缓存组元数据补丁；这里改为要求补丁已封装到镜像，因此无需该 ConfigMap。可使用 `swr.cn-north-4.myhuaweicloud.com/runner/dynamo-vllm-deepseek:1.6.2-nixl132-kv128`，或自行准备具备相同补丁与依赖的兼容镜像。封装镜像已在两台 A100 以该 Pod 模板完成 1P1D 生成与 NIXL/TCP KV 传输冒烟验证；实际运行时按集群要求为 Pod 添加了整卡资源池注解。Frontend 本次以独立 Docker 实例运行，尚未重新通过 GPUStack UI 创建 provider。冒烟验证不代表性能基准或模型精度验收。

### 8.1 渲染并创建

复制并修改 `values.local`，填写两个节点、模型宿主机路径、推理镜像、etcd 地址，以及 Frontend 运行时镜像。已存在该文件时直接检查配置。

```bash
cp values.example values.local
python3 scripts/render.py 05-deepseek-1p1d.yaml \
  --values values.local --output rendered/05-deepseek-1p1d.yaml
python3 scripts/render.py 06-dynamo-pd-frontend-provider.yaml \
  --values values.local --output rendered/06-dynamo-pd-frontend-provider.yaml
```

在 GPUStack **KV Cache → Manage Providers** 中合并 `rendered/06-dynamo-pd-frontend-provider.yaml`，创建 Dynamo DeepSeek 1P1D Frontend；启动后记录 Frontend 地址，检查它所用的 etcd 与 Pod 配置一致。确保 Kubernetes 命名空间 `dynamo-mooncake-lab` 已存在，然后在目标集群创建两个 Pod：

```bash
kubectl apply -f rendered/05-deepseek-1p1d.yaml
kubectl -n dynamo-mooncake-lab get pods -o wide
```

模板使用 `hostNetwork` 和 `hostIPC`，须按集群实际情况检查端口、资源隔离和 GPU 可用性。如果集群通过 GPU 资源池调度，还需要在两个 Pod 的 metadata 中填写本集群指定的资源池注解；默认资源池不存在时 Pod 无法调度。确保两个 Pod 与 Frontend、etcd 网络互通；Frontend 运行时镜像、模型元数据与两侧模型版本也需匹配。

### 8.2 验证阶段交接与压测

先检查 Frontend 的 `/health` 和 Pod 日志，确认 Prefill、Decode 均已注册并就绪。通过 GPUStack 导入 `04-gpustack-entry.yaml`（将 `FRONTEND_HOST` 和 `FRONTEND_PORT` 指向此 P/D Frontend），创建模型路由，在 Playground 发起实际生成请求。结合请求返回的阶段标识和两端日志，确认 Prefill 与 Decode 分别落在不同实例，且 NIXL 兼容性及 KV 传输成功；单次 Playground 回复本身不足以证明阶段交接。

在 **Benchmarks** 中选择该路由，用与聚合双副本一致的模型、GPU 数、输入输出长度、前缀分布、并发和随机种子执行对照。分别记录请求完成数、TTFT P50/P95、TPOT、请求吞吐及 NIXL 传输日志。长输入样例使用 120 个约 12K token 的前缀、3K token 输入和 64 token 输出，并发 4 / 8；长输出样例使用 512-token 前缀、1,024-token 输入和 512-token 输出。切换配置时检查缓存状态。

本次实测结果与请求完成量见前述补测说明。TCP 实验结果不代表 RDMA 性能；两个阶段各一个实例时，单阶段故障会影响服务。

## 9. 1P1D + Mooncake Store 跨请求复用

在 1P1D 上增加共享前缀缓存：Prefill 使用 `MultiConnector`，同时运行 `NixlConnector`（producer）与 `MooncakeStoreConnector`（`kv_both`）；Decode 使用 `NixlConnector`（consumer）。Prefill 为后续请求写入或读取 Mooncake Store，再通过 NIXL 将当前请求的 KV 交给 Decode。该组合使用 TCP 和同一 TP8 模型配置。

`templates/07-deepseek-1p1d-mooncake.yaml` 含共享缓存配置及两个 Pod；`templates/08-dynamo-pd-store-frontend-provider.yaml` 为对应的 KV 路由 Frontend。使用独立的 Store 和 Dynamo 发现命名空间，准备支持实验中 DeepSeek 模型、NIXL 和 Mooncake 的镜像；在 values 文件中设置节点、模型路径、镜像、etcd 与 Mooncake Master 地址。确保 Frontend 可以读取模型元数据。

```bash
python3 scripts/render.py 07-deepseek-1p1d-mooncake.yaml \
  --values values.local --output rendered/07-deepseek-1p1d-mooncake.yaml
python3 scripts/render.py 08-dynamo-pd-store-frontend-provider.yaml \
  --values values.local --output rendered/08-dynamo-pd-store-frontend-provider.yaml
```

在 GPUStack 的 **KV Cache → Manage Providers** 中合并 Frontend provider，创建并确保其 etcd 与模板一致。准备 Mooncake Master / Store，确保两个 Pod 可访问。按集群 GPU 资源池要求填写 Pod 注解，创建渲染后的资源，再检查 Frontend `/health` 和 Pod 日志。

```bash
kubectl apply -f rendered/07-deepseek-1p1d-mooncake.yaml
kubectl -n dynamo-mooncake-lab get pods -o wide
```

当前实验镜像的 Dynamo 在 `MultiConnector` 包裹 `NixlConnector` 时不会自动设置 NIXL 跨节点握手地址；模板在 Prefill 侧通过 `status.hostIP` 显式设置 `VLLM_NIXL_SIDE_CHANNEL_HOST`。如果实际传输网络使用其他地址，应设置为 Decode 可访问的对应地址。这个参数需结合目标镜像版本和网络配置检查。

**验证共享读取与 P/D 交接：** 先发送长前缀请求并等待 Store 写入，记录实例 ID、缓存 token 和 NIXL 传输；重建 Prefill 清除本地缓存，保留同一个 Store，再发送相同前缀、不同问题。读取端查看缓存 token 与 Prefill 的 `MooncakeStoreConnector load_get` 计数、失败数，同时在 Decode 日志核对 NIXL 成功传输。重建后应重新确认 Prefill 已注册。命中信息应与 Store 日志交叉检查。

2026-12-04 功能验证使用独立 Docker Frontend 与 64 GiB 内存 Store、Kubernetes 推理 Pod；实跑时加了本集群整卡资源池注解。修复握手地址后，两份约 15K token 长文档各完成写入、Prefill 重建和跨请求读取；读取请求各复用 15,104 token，Store 记录读取且无失败，Decode 对两次请求合计记录 16 次成功传输（8 个 TP rank × 2）。该结果是功能验证，不作为性能收益结论。模板依据实跑配置整理并完成渲染及结构检查；GPUStack UI 创建该组合及从公开模板重新部署尚需单独验证。


### 9.1 长前缀复用的配对对照

在两台服务器各使用 8 张 A100、TP8、TCP、64 GiB Mooncake 主机内存池及每 GPU 4 GiB KV 限额的条件下，以单并发发送 20 条不同的合成长文档请求（每条输入 15,226 token、输出 32 token）。基线使用纯 1P1D 并以冷前缀运行；共享组先写入同一批前缀，等待写入完成，重启 Prefill 清除本地缓存，再按相同顺序读取。请求均直连 Dynamo Frontend，计时从发起请求到收到首个非空输出。

| 拓扑 | 有效请求 | 共享前缀命中 | TTFT P50 | TTFT P95（最近秩） |
| --- | ---: | ---: | ---: | ---: |
| 纯 1P1D，冷前缀 | 20 / 20 | 0 / 20 | 2,018.48 ms | 2,033.15 ms |
| 1P1D + Mooncake，预热后读取 | 20 / 20 | 20 / 20 | 675.67 ms | 699.10 ms |

共享组每次复用 15,104 token，Mooncake 读取记录的失败数为 0；Decode 侧记录 NIXL 成功传输。上述计时不包含共享池预热和 Prefill 重启；这是一轮合成工作集、单并发对照，应结合实际前缀重复率、并发、共享池容量、预热成本与网络条件评估。GPUStack Playground 另行验证了通过模型入口调用该组合。

## 10. 场景配方速查：从推理 Pod 到 GPUStack 入口

以下模板由已验证的实验配置整理，节点名称、路径、服务地址和镜像通过 `values.local` 配置。先准备可访问的 etcd、两个节点各 8 张可用 A100、同版本模型权重，以及已包含缓存组元数据适配补丁的 DeepSeek/A100 vLLM 镜像；按集群资源池要求修改 Pod 注解。模板使用 host network 和 host IPC，应检查端口、节点网络及权限。Frontend 与推理 Pod 使用相同 etcd、发现命名空间并能读取模型元数据。模板的渲染和结构已验证；在新环境仍需按实际配置完成端到端验收。

| 场景 | 推理 Pod 模板 | Frontend provider | 其他组件 |
| --- | --- | --- | --- |
| 双副本 + 缓存感知 | `09-deepseek-local-workers.yaml` | `10-dynamo-kv-frontend-provider.yaml` | etcd |
| 双副本 + 共享缓存 | `11-deepseek-shared-workers.yaml` | `10-dynamo-kv-frontend-provider.yaml` | etcd、`03-mooncake-provider.yaml` |
| 1P1D | `05-deepseek-1p1d.yaml` | `06-dynamo-pd-frontend-provider.yaml` | etcd、NIXL/UCX TCP |
| 1P1D + 共享缓存 | `07-deepseek-1p1d-mooncake.yaml` | `08-dynamo-pd-store-frontend-provider.yaml` | etcd、Mooncake、NIXL/UCX TCP |

`09` 和 `11` 依据补测 Pod 整理：32K 最大上下文、每卡 4 GiB KV 限额、128-token block 和 KV 事件。`09` 不连接共享池；`11` 开启 MooncakeStoreConnector，并通过 ConfigMap 配置共享池地址。这些是实验参数。`10` 将 Frontend 设为 `--router-mode kv`；原 `02` 模板为 round-robin，适用于此前轮询对照。

例如，先在 `values.local` 填写 `NODE_A`、`NODE_B`、`DEEPSEEK_MODEL_PATH`、`DEEPSEEK_VLLM_IMAGE`、`ETCD_HOST`、`ETCD_PORT`，并渲染双副本配方：

```bash
python3 scripts/render.py 09-deepseek-local-workers.yaml --values values.local --output rendered/09-workers.yaml
python3 scripts/render.py 10-dynamo-kv-frontend-provider.yaml --values values.local --output rendered/10-provider.yaml
kubectl create namespace dynamo-mooncake-lab --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -f rendered/09-workers.yaml
kubectl -n dynamo-mooncake-lab get pods -o wide
```

在 GPUStack 的 **KV Cache → Manage Providers** 中将 `rendered/10-provider.yaml` 的 provider 合并到已有列表，创建 Frontend。将 Frontend 地址填入 values 文件后，渲染 `04-gpustack-entry.yaml`，在 **Deployments → Import YAML** 导入该 CPU 入口模型，在 Routes 将路由指向入口；随后通过 Playground 和 Benchmarks 访问。该入口是转发服务，模型权重由 Kubernetes 中的推理 Pod 加载。

共享缓存配方还需先渲染 `03-mooncake-provider.yaml` 并通过 GPUStack 创建 Mooncake Master/Store，填写 `MOONCAKE_HOST` 和 `MOONCAKE_PORT`，再渲染并创建 `11-deepseek-shared-workers.yaml`。P/D 和 P/D + Mooncake 分别按表中模板及第 8、9 节配置 Frontend 与推理 Pod。切换实验拓扑前清理自己创建的上一组实验资源，并核对节点 GPU 可用性。
