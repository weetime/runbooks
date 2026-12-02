"""交互验证独立 Mooncake Store 暂停与恢复；需在另一个终端操作容器。"""
import argparse, json, time, urllib.request, uuid
p = argparse.ArgumentParser()
p.add_argument('--frontend', required=True)
p.add_argument('--worker-a', type=int, required=True)
p.add_argument('--worker-b', type=int, required=True)
args = p.parse_args()
def prompt():
    return uuid.uuid4().hex + '多节点推理缓存复用与故障恢复。'*160 + '请只回答验证完成。'
def request(label, target, text):
    body={'model':'Qwen3-8B','messages':[{'role':'user','content':text}],
          'temperature':0,'max_tokens':16,'chat_template_kwargs':{'enable_thinking':False},
          'nvext':{'extra_fields':['worker_id','engine_data'],'backend_instance_id':target}}
    req=urllib.request.Request(args.frontend.rstrip('/')+'/v1/chat/completions',
        json.dumps(body,ensure_ascii=False).encode(),{'Content-Type':'application/json'})
    with urllib.request.urlopen(req,timeout=120) as response:
        d=json.load(response);status=response.status
    worker=d['nvext']['worker_id']['prefill_worker_id']
    if worker!=target:raise RuntimeError('实际实例与指定实例不同')
    u=d['usage'];print(label, 'HTTP',status,'实例',worker,'输入',u['prompt_tokens'],
                       '缓存',u.get('prompt_tokens_details',{}).get('cached_tokens',0),flush=True)
shared=prompt()
request('A 预热',args.worker_a,shared)
time.sleep(8)
input('在另一个终端暂停实验 Store；等待约 25 秒后按回车：')
request('A 本地前缀',args.worker_a,shared)
request('B 相同前缀',args.worker_b,shared)
request('B 冷前缀',args.worker_b,prompt())
input('在另一个终端恢复 Store，服务恢复后按回车：')
for a,b in ((args.worker_a,args.worker_b),(args.worker_b,args.worker_a)):
    value=prompt();request('恢复后写入',a,value);time.sleep(8);request('恢复后读取',b,value)
