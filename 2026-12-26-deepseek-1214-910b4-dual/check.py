"""Offline only. Replace the vllm executable with a printer to check argv."""
from pathlib import Path
import hashlib,json,os,subprocess,tempfile,ast
root=Path(__file__).resolve().parent
def sha(p):return hashlib.sha256(p.read_bytes()).hexdigest()
for f in root.rglob('*.py'):ast.parse(f.read_text())
for f in root.rglob('*.sh'):subprocess.run(['bash','-n',str(f)],check=True)
for name,h in [('upstream-proxy','f5752a0900f519fba0f87edc5a46b6670671cf8a2b358c24b9bf4656576a72a3'),('proxy-no-reuse','950e9172556b5236cfd93631b450e0c6c6f7a9b08d892c78718bc2ba7135351b')]:
 assert sha(root/'gateway'/(name+'.py'))==h
with tempfile.TemporaryDirectory() as tmp:
 stub=Path(tmp)/'vllm'
 stub.write_text('#!/bin/bash\nprintf "%s\\0" "$@"\n')
 stub.chmod(0o755)
 for name in ['engine','optional/cpu64','optional/cpu128','optional/cpu256']:
  d=root/name
  for row in (d/'recipe.sha').read_text().splitlines():
   h,f=row.split()
   assert sha(d/f)==h,f
  for role in ('APD' if name in ['engine','optional/cpu64'] else 'A'):
   script=(d/'serve.sh').read_text().replace('/recipe/',str(d)+'/')
   assert 'exec vllm serve' in script
   env=dict(os.environ,PATH=tmp+':'+os.environ['PATH'],ROLE=role,PEER_IP="192.0.2.10" if role=="D" else "192.0.2.20",NIC='eth0' if role=='D' else 'eth0',NODE_IP='192.0.2.20' if role=='D' else '192.0.2.10')
   args=subprocess.check_output(['bash','-c',script],env=env).decode().strip('\0').split('\0')
   def v(k):return args[args.index('--'+k)+1]
   assert v('max-num-batched-tokens')==('400' if role=='D' else '4096')
   assert v('max-num-seqs')==('16' if role=='P' else '32')
   assert ('--enable-prefix-caching' in args)==(role!='D')
   assert ('--async-scheduling' in args)==(role=='D')
   assert ('--enforce-eager' in args)==(role=='P')
   assert v('tensor-parallel-size')=='8' and v('max-model-len')=='1048576'
   assert json.loads(v('engram-config'))['cpu_offload']
   for k in ('additional-config','speculative-config','compilation-config','model-loader-extra-config'):json.loads(v(k))
   if name=='engine' and role=='A':assert '--kv-transfer-config' not in args
   else:
    k=json.loads(v('kv-transfer-config'))
    assert k==json.loads((d/(role+'.json')).read_text())
    if role in 'PD':
     t=k['kv_connector_extra_config']['connectors'][0] if k['kv_connector']=='MultiConnector' else k
     assert t['kv_port']==(30000 if role=='P' else 30100)
    if name!='engine' and role!='D':
     t=k['kv_connector_extra_config']['connectors'][1] if role=='P' else k
     assert t['kv_connector_extra_config']['cpu_bytes_to_use']==int(name.split('cpu')[1])*2**30
   print(name,role,'OK')
