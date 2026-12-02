"""使用两个独立 vLLM worker 定向验证共享前缀。"""
import argparse,json,time,urllib.request,uuid
p=argparse.ArgumentParser();p.add_argument('--frontend',required=True);p.add_argument('--worker-a',type=int,required=True);p.add_argument('--worker-b',type=int,required=True);p.add_argument('--pairs',type=int,default=5);p.add_argument('--wait',type=float,default=8);a=p.parse_args()
for direction,writer,reader in [('A→B',a.worker_a,a.worker_b),('B→A',a.worker_b,a.worker_a)]:
 for i in range(a.pairs):
  text='Experiment '+uuid.uuid4().hex+'\n'+('Efficient inference services cache prior attention keys and values to avoid redundant prefix computation. '*85)+'\nAnswer: '
  for role,target in [('writer',writer),('reader',reader)]:
   body={'model':'deepseek-v4.1-flash-1017','prompt':text,'temperature':0,'max_tokens':8,'nvext':{'extra_fields':['worker_id','engine_data'],'backend_instance_id':target}}
   req=urllib.request.Request(a.frontend.rstrip('/')+'/v1/completions',json.dumps(body).encode(),{'Content-Type':'application/json'})
   with urllib.request.urlopen(req,timeout=180) as response:d=json.load(response)
   actual=d['nvext']['worker_id']['prefill_worker_id'];u=d['usage'];assert actual==target,'实际实例与指定实例不一致'
   print(json.dumps({'direction':direction,'pair':i+1,'role':role,'actual':actual,'prompt_tokens':u['prompt_tokens'],'cached_tokens':u.get('prompt_tokens_details',{}).get('cached_tokens'),'output':d['choices'][0]['text']},ensure_ascii=False),flush=True)
   if role=='writer':time.sleep(a.wait)
