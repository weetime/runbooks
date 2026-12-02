# DeepSeek 大模型多实例部署：vLLM 如何接入 Mooncake 共享 KV Cache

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

## 6. 判据与复算

实验定向 A→B、B→A 各 5 对：每个 writer 缓存为 0；10 个 reader 均返回 1,280 个缓存 token。两个实例在对应时间窗口记录 `load_get`，失败键和错误数为 0。读取日志尚未与每个外部请求 ID 逐一关联。一对请求的 writer、reader 均返回空文本，因此该对只用于缓存字段观察；简单 1+1 回答由另一次 Playground 请求验证。

## 7. 已知坑

- 不要将 MooncakeStoreConnector 的跨请求共享缓存与 P/D 阶段间 KV 传输混为一谈；本实验为两个聚合实例，不是 P/D 分离。
- 首次配置因 `expandable_segments:True` 与 MooncakeStoreConnector 不兼容而退出；实验最终未启用该设置。
- 独立 Master 的 admin 端口需要按环境避让；实际参数可参见 provider 模板。节点、网络与资源限制必须符合本地集群设置。
- 未进行正式性能基准或任务精度评估；Frontend 元数据持久化和完整镜像构建仍需独立完成。SGLang + DeepSeek 在本次 A100 镜像中未通过，不属于此处已验证组合。
