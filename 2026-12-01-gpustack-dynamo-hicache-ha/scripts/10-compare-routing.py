"""比较缓存感知和轮询路由；两个 Frontend 必须连接同一组实例。"""
import argparse, json, random, time, urllib.request, uuid
p = argparse.ArgumentParser()
p.add_argument('--kv', required=True, help='KV Router Frontend URL')
p.add_argument('--rr', required=True, help='轮询 Frontend URL')
p.add_argument('--worker-a', required=True, type=int)
p.add_argument('--worker-b', required=True, type=int)
args = p.parse_args()

def request(url, prefix, target=None):
    nvext = {'extra_fields': ['worker_id', 'engine_data']}
    if target is not None:
        nvext['backend_instance_id'] = target
    body = {'model': 'Qwen3-8B', 'messages': [{'role':'system','content':prefix},
            {'role':'user','content':'只回答 OK /no_think'}], 'temperature':0,
            'max_tokens':8, 'chat_template_kwargs':{'enable_thinking':False}, 'nvext':nvext}
    req = urllib.request.Request(url.rstrip('/')+'/v1/chat/completions',
          json.dumps(body,ensure_ascii=False).encode(), {'Content-Type':'application/json'})
    with urllib.request.urlopen(req, timeout=90) as response:
        return json.load(response)

order = [(mode, worker) for mode in ('kv', 'rr')
         for worker in (args.worker_a, args.worker_b) for _ in range(10)]
random.Random(20261201).shuffle(order)
rows=[]
for mode,target in order:
    prefix = ('实验文档 '+uuid.uuid4().hex+'：多节点推理的缓存感知路由。')*60
    warm=request(args.kv,prefix,target)
    assert warm['nvext']['worker_id']['prefill_worker_id']==target
    time.sleep(1.2)
    result=request(args.kv if mode=='kv' else args.rr,prefix)
    worker=result['nvext']['worker_id']['prefill_worker_id']
    hit=result['nvext']['engine_data']['kv_cache_hit']
    rows.append({'mode':mode,'selected_warmed':worker==target,
                 'prompt_tokens':hit['prompt_tokens'],'reused_tokens':hit['reused_tokens']})
for mode in ('kv','rr'):
    selected=[r for r in rows if r['mode']==mode]
    total=sum(r['prompt_tokens'] for r in selected)
    hits=sum(r['reused_tokens'] for r in selected)
    print(mode, '选中预热实例:',sum(r['selected_warmed'] for r in selected), '/',len(selected),
          '复用 token:',hits,'/',total,'复用率:',round(hits/total*100,2),'%')
