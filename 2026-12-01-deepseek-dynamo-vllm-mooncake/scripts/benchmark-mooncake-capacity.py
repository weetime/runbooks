import argparse, hashlib, json, pathlib, time, urllib.request, uuid
p=argparse.ArgumentParser(description='Compare shared-cache capacity with a fixed long-prefix workload');p.add_argument('--frontend',required=True);p.add_argument('--data-dir',required=True);p.add_argument('--model',default='deepseek-v4.1-flash-1017');p.add_argument('--mode',choices=['256g','2g','baseline'],required=True);p.add_argument('--writer',type=int);p.add_argument('--reader',type=int,required=True);p.add_argument('--phase',choices=['warm','read','both'],default='both');p.add_argument('--count',type=int,default=100);p.add_argument('--repetitions',type=int,default=1060);a=p.parse_args()
root=pathlib.Path(a.data_dir);root.mkdir(parents=True,exist_ok=True);dataset=root/'dataset.json'
if not dataset.exists():
 d=[]
 for i in range(a.count):
  marker=uuid.uuid4().hex;prompt='Document '+marker+'\n'+('Efficient inference services cache prior attention keys and values to avoid redundant prefix computation. '*a.repetitions)+'\nAnswer in one word: '
  d.append({'index':i+1,'prompt':prompt,'sha256':hashlib.sha256(prompt.encode()).hexdigest()})
 dataset.write_text(json.dumps(d,ensure_ascii=False,indent=2))
else:d=json.loads(dataset.read_text())
def req(item,target,stream):
 q={'model':a.model,'prompt':item['prompt'],'temperature':0,'max_tokens':16,'min_tokens':16,'ignore_eos':True,'stream':stream,'nvext':{'extra_fields':['worker_id','engine_data'],'backend_instance_id':target}}
 if stream:q['stream_options']={'include_usage':True}
 request=urllib.request.Request(a.frontend.rstrip('/')+'/v1/completions',json.dumps(q).encode(),{'Content-Type':'application/json'});start=time.monotonic();first=None;usage=None;nv={};content='';finish=None
 with urllib.request.urlopen(request,timeout=600) as res:
  if stream:
   for line in res:
    if not line.startswith(b'data:'):continue
    raw=line[5:].strip()
    if not raw or raw==b'[DONE]':continue
    r=json.loads(raw);usage=r.get('usage') or usage;nv=r.get('nvext') or nv
    for c in r.get('choices',[]):
     part=c.get('text') or '';finish=c.get('finish_reason') or finish
     if part and first is None:first=time.monotonic()
     content+=part
  else:
   r=json.load(res);usage=r.get('usage');nv=r.get('nvext') or {};content=''.join(c.get('text','') for c in r.get('choices',[]));finish=r['choices'][0].get('finish_reason')
 end=time.monotonic();actual=nv.get('worker_id',{}).get('prefill_worker_id')
 if actual!=target:raise RuntimeError(f'worker mismatch {actual} != {target}')
 if usage is None or not content:raise RuntimeError('missing usage or content')
 return {'actual_worker':actual,'prompt_tokens':usage['prompt_tokens'],'cached_tokens':(usage.get('prompt_tokens_details') or {}).get('cached_tokens'),'completion_tokens':usage['completion_tokens'],'ttft_ms':round((first-start)*1000,2) if first else None,'duration_ms':round((end-start)*1000,2),'finish_reason':finish}
out=root/f'{a.mode}-results.json';rows=json.loads(out.read_text()) if a.phase=='read' and out.exists() else []
def save():out.write_text(json.dumps(rows,indent=2,ensure_ascii=False))
if a.mode!='baseline' and a.phase!='read':
 for item in d:
  row={'index':item['index'],'prompt_hash':item['sha256'],'writer':req(item,a.writer,True)};rows.append(row);save();print(a.mode,'warm',item['index'],json.dumps(row['writer']),flush=True)
 print('waiting for asynchronous cache writes',flush=True);time.sleep(20)
elif a.mode=='baseline':rows=[{'index':x['index'],'prompt_hash':x['sha256']} for x in d]
if a.phase=='warm':raise SystemExit(0)
for item,row in zip(d,rows):
 row['reader']=req(item,a.reader,True);save();print(a.mode,'read',item['index'],json.dumps(row['reader']),flush=True)
