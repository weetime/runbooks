# Copy to config.local.sh on each host. Replace the documentation addresses.
export FIRST_IP=192.0.2.10
export SECOND_IP=192.0.2.20
export NODE_INDEX=1  # 1 on first host, 2 on second
export MODEL_DIR=/srv/models/DeepSeek-V4.1-Flash-1214-w4a8
export KUBE_CONTEXT='' # explicit local context, or standalone on a dedicated non-Kubernetes host
export ALLOW_COMPACT=0
export ENVOY_IMAGE='' # local ARM64 image with /usr/local/bin/envoy
export ENVOY_NS=ds1214
