import argparse,hashlib,json,time,urllib.request,uuid,datetime
from pathlib import Path
p=argparse.ArgumentParser();p.add_argument('--frontend',required=True);p.add_argument('--data-dir',type=Path,required=True);p.add_argument('--mode',choices=['shared','baseline'],required=True);p.add_argument('--writer',type=int);p.add_argument('--reader',type=int,required=True);p.add_argument('--count',type=int,default=5);p.add_argument('--wait',type=float,default=8);args=p.parse_args()
root=args.data_dir;root.mkdir(parents=True,exist_ok=True)
url=args.frontend.rstrip('/')+'/v1/completions';datafile=root/'dataset.json'
if args.mode=='shared' and args.writer is None:p.error('--writer is required in shared mode')
if args.mode=='baseline' and not datafile.exists():p.error('baseline requires the dataset generated in shared mode')
if not datafile.exists():
 dataset=[]
 for size,rep in [('medium',260),('long',450)]:
  for i in range(args.count):
   unique=uuid.uuid4().hex;prompt='Document '+unique+'\n'+('Efficient inference services cache prior attention keys and values to avoid redundant prefix computation. '*rep)+'\nAnswer in one word: '
   dataset.append({'label':size,'index':i+1,'prompt':prompt,'sha256':hashlib.sha256(prompt.encode()).hexdigest()})
 datafile.write_text(json.dumps(dataset,ensure_ascii=False,indent=2))
else:dataset=json.loads(datafile.read_text())
rows=[];out=root/(args.mode+'-results.json')
def req(prompt,target,stream):
 q={'model':'deepseek-v4.1-flash-1017','prompt':prompt,'temperature':0,'max_tokens':16,'min_tokens':16,'ignore_eos':True,'stream':stream,'nvext':{'extra_fields':['worker_id','engine_data'],'backend_instance_id':target}}
 if stream:q['stream_options']={'include_usage':True}
 request=urllib.request.Request(url,json.dumps(q).encode(),{'Content-Type':'application/json'});t=time.monotonic();first=None;usage=None;nv={};response_text='';finish=None;request_id=None
 with urllib.request.urlopen(request,timeout=240) as res:
  if stream:
   for line in res:
    if not line.startswith(b'data:'):continue
    raw=line[5:].strip()
    if raw==b'[DONE]':break
    if not raw:continue
    d=json.loads(raw);usage=d.get('usage') or usage;nv=d.get('nvext') or nv;request_id=d.get('id') or request_id
    for choice in d.get('choices',[]):
     part=choice.get('text') or '';finish=choice.get('finish_reason') or finish
     if part and first is None:first=time.monotonic()
     response_text+=part
  else:
   d=json.load(res);usage=d.get('usage');nv=d.get('nvext') or {};request_id=d.get('id');response_text=''.join(c.get('text','') for c in d.get('choices',[]));finish=d['choices'][0].get('finish_reason')
 end=time.monotonic();actual=nv.get('worker_id',{}).get('prefill_worker_id');cached=(usage or {}).get('prompt_tokens_details',{}).get('cached_tokens')
 if actual!=target:raise RuntimeError(f'wrong or missing worker: expected {target}, got {actual}')
 if usage is None:raise RuntimeError('missing usage')
 return {'target':target,'actual':actual,'request_id':request_id,'prompt_tokens':usage['prompt_tokens'],'cached_tokens':cached,'completion_tokens':usage['completion_tokens'],'first_content_ms':round((first-t)*1000,2) if first is not None else None,'duration_ms':round((end-t)*1000,2),'finish_reason':finish,'output_empty':not bool(response_text.strip())}
for item in dataset:
 print(args.mode,item['label'],item['index'],flush=True)
 try:
  if args.mode=='shared':
   writer=req(item['prompt'],args.writer,False);time.sleep(args.wait);reader=req(item['prompt'],args.reader,True);local=req(item['prompt'],args.reader,True)
   entry={'condition':'shared','writer':writer,'reader':reader,'local':local}
  else:entry={'condition':'baseline','reader':req(item['prompt'],args.reader,True)}
  entry.update({'label':item['label'],'index':item['index'],'prompt_hash':item['sha256'],'utc':datetime.datetime.now(datetime.timezone.utc).isoformat()})
 except Exception as e:
  entry={'condition':args.mode,'label':item['label'],'index':item['index'],'prompt_hash':item['sha256'],'error':type(e).__name__+': '+str(e)};rows.append(entry);out.write_text(json.dumps(rows,ensure_ascii=False,indent=2));raise
 rows.append(entry);out.write_text(json.dumps(rows,ensure_ascii=False,indent=2));print(json.dumps(entry,ensure_ascii=False),flush=True)
