"""定向验证 SGLang 实例之间的前缀缓存复用；不包含任何凭据。"""
import argparse, json, time, urllib.request, uuid

p = argparse.ArgumentParser()
p.add_argument('--frontend', required=True, help='Dynamo Frontend URL')
p.add_argument('--writer', required=True, type=int, help='写入端实例 ID')
p.add_argument('--reader', required=True, type=int, help='读取端实例 ID')
p.add_argument('--decode', type=int, help='P/D 模式的 Decode 实例 ID')
p.add_argument('--wait', type=float, default=8)
args = p.parse_args()

prompt = uuid.uuid4().hex + '多节点推理需要协调缓存共享与请求路由。' * 150 + '请只回答验证完成。'

def request(target):
    nvext = {'extra_fields': ['worker_id', 'engine_data']}
    if args.decode is None:
        nvext['backend_instance_id'] = target
    else:
        nvext['prefill_worker_id'] = target
        nvext['backend_instance_id'] = args.decode
    payload = {'model': 'Qwen3-8B', 'messages': [{'role': 'user', 'content': prompt}],
               'max_tokens': 16, 'temperature': 0,
               'chat_template_kwargs': {'enable_thinking': False}, 'nvext': nvext}
    req = urllib.request.Request(args.frontend.rstrip('/') + '/v1/chat/completions',
        json.dumps(payload, ensure_ascii=False).encode(), {'Content-Type': 'application/json'})
    with urllib.request.urlopen(req, timeout=120) as response:
        result = json.load(response)
    actual = result['nvext']['worker_id']
    if actual['prefill_worker_id'] != target:
        raise RuntimeError('请求实际落点与指定的 Prefill 实例不同')
    if args.decode is not None and actual['decode_worker_id'] != args.decode:
        raise RuntimeError('请求实际落点与指定的 Decode 实例不同')
    usage = result['usage']
    return {'prefill_worker_id': actual['prefill_worker_id'],
            'decode_worker_id': actual['decode_worker_id'],
            'prompt_tokens': usage['prompt_tokens'],
            'cached_tokens': usage.get('prompt_tokens_details', {}).get('cached_tokens', 0),
            'answer': result['choices'][0]['message']['content']}

print('writer:', json.dumps(request(args.writer), ensure_ascii=False))
time.sleep(args.wait)
print('reader:', json.dumps(request(args.reader), ensure_ascii=False))
