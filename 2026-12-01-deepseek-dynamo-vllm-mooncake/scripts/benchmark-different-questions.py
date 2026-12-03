import argparse,hashlib,json,time,urllib.request,uuid
from pathlib import Path
p=argparse.ArgumentParser(description='Compare cross-node cache reuse for the same document and different questions');p.add_argument('--frontend',required=True);p.add_argument('--data-dir',required=True);p.add_argument('--model',default='deepseek-v4.1-flash-1017');p.add_argument('--mode',choices=['shared','baseline'],required=True);p.add_argument('--writer',type=int);p.add_argument('--reader',type=int,required=True);a=p.parse_args();root=Path(a.data_dir);root.mkdir(parents=True,exist_ok=True);datafile=root/'dataset.json'
if not datafile.exists():
 d=[]
 for i in range(30):
  marker=uuid.uuid4().hex;prefix='Document '+marker+'\n'+('Efficient inference services cache prior attention keys and values to avoid redundant prefix computation. '*1060)+'\n'
  first=prefix+'Question: What is this document about? Answer in a short sentence.';second=prefix+'Question: How does the system avoid redundant computation? Answer in a short sentence.'
  d.append({'round':i//10+1,'index':i%10+1,'writer_prompt':first,'reader_prompt':second,'prefix_sha256':hashlib.sha256(prefix.encode()).hexdigest(),'reader_sha256':hashlib.sha256(second.encode()).hexdigest()})
 datafile.write_text(json.dumps(d,ensure_ascii=False,indent=2))
else:d=json.loads(datafile.read_text())
def req(text,target,stream):
 q={'model':a.model,'prompt':text,'temperature':0,'max_tokens':16,'min_tokens':16,'ignore_eos':True,'stream':stream,'nvext':{'extra_fields':['worker_id','engine_data'],'backend_instance_id':target}}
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
 end=time.monotonic();actual=nv.get('worker_id',{}).get('prefill_worker_id');assert actual==target,(actual,target);assert usage and content and finish=='length'
 return {'actual_worker':actual,'prompt_tokens':usage['prompt_tokens'],'cached_tokens':(usage.get('prompt_tokens_details') or {}).get('cached_tokens'),'completion_tokens':usage['completion_tokens'],'ttft_ms':round((first-start)*1000,2) if first else None,'duration_ms':round((end-start)*1000,2),'finish_reason':finish,'answer_excerpt':content[:200]}
out=root/(a.mode+'-results.json');rows=[]
def save():out.write_text(json.dumps(rows,ensure_ascii=False,indent=2))
if a.mode=='shared':
 for item in d:
  row={k:item[k] for k in ['round','index','prefix_sha256','reader_sha256']};row['writer']=req(item['writer_prompt'],a.writer,False);rows.append(row);save();print('warm',item['round'],item['index'],row['writer']['cached_tokens'],flush=True)
 print('waiting for asynchronous writes',flush=True);time.sleep(20)
else:rows=[{k:item[k] for k in ['round','index','prefix_sha256','reader_sha256']} for item in d]
read_start=time.monotonic()
for item,row in zip(d,rows):
 row['reader']=req(item['reader_prompt'],a.reader,True);save();print(a.mode,'read',item['round'],item['index'],json.dumps(row['reader'],ensure_ascii=False),flush=True)

elapsed=time.monotonic()-read_start
(root/(a.mode+'-timing.json')).write_text(json.dumps({'requests':len(rows),'elapsed_seconds':round(elapsed,4),'requests_per_second':round(len(rows)/elapsed,6)},indent=2))
