#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
[[ ${NODE_INDEX:?} == 1 ]] || exit 1
python3 - "$FIRST_IP" "$SECOND_IP" <<'PYTHON'
import ipaddress,sys
a,b=map(ipaddress.IPv4Address,sys.argv[1:])
if a==b: raise SystemExit("duplicate IP")
PYTHON
ip -o -4 addr show | grep -F " $FIRST_IP/" > /dev/null
test -z "$(ss -lntH 'sport = :18662')"
for host in "$FIRST_IP" "$SECOND_IP"; do
  curl --noproxy '*' --max-time 10 -fsS "http://$host:18661/health"
done
case "${1:?A or B}" in
 A)
  cfg=$(mktemp)
  trap 'rm -f "$cfg"' EXIT
  sed "s/FIRST_IP/$FIRST_IP/g;s/SECOND_IP/$SECOND_IP/g" envoy.yaml > "$cfg"
  nerdctl -n "${ENVOY_NS:?}" run -d --name ds1214-entry-a --pull never --net host --user 0:0 \
    -v "$cfg:/tmp/dual.yaml:ro" --entrypoint /usr/local/bin/envoy \
    "${ENVOY_IMAGE:?}" \
    -c /tmp/dual.yaml --disable-hot-restart --concurrency 1
  ;;
 B)
  case "${2:-no-reuse}" in
    no-reuse) file=proxy-no-reuse.py;;
    upstream) file=upstream-proxy.py;;
    *) exit 2;;
  esac
  nerdctl -n ds1214 run -d --name ds1214-entry-b --pull never --net host \
    -v "$PWD:/bench:ro" -w /bench --entrypoint python3 \
    quay.io/ascend/vllm-ascend:v0.35.0rc1 "/bench/$file" \
    --host 127.0.0.1 --port 18662 \
    --prefiller-hosts "$FIRST_IP" --prefiller-ports 18661 \
    --decoder-hosts "$SECOND_IP" --decoder-ports 18661 \
    --workers 1 --max-retries 1
  ;;
 *) exit 2;;
esac
