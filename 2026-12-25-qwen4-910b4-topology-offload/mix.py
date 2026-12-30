"""Local TP1 fan-out, no retries. Each request uses one replica."""
from aiohttp import web,ClientSession,ClientTimeout,TCPConnector
import itertools
pool=list(range(18440,18448))
busy={k:0 for k in pool}
turn=itertools.count()
async def lifespan(app):
 async with ClientSession(connector=TCPConnector(limit=0),timeout=ClientTimeout(total=3600)) as session:
  app['client']=session
  yield
async def relay(req):
 if req.path not in ('/health','/v1/models','/v1/chat/completions','/v1/completions'):raise web.HTTPNotFound()
 payload=await req.read()
 t=next(turn)%8
 i=min(pool,key=lambda k:(busy[k],(k-18440-t)%8))
 busy[i]+=1
 try:
  async with req.app['client'].request(req.method,f'http://127.0.0.1:{i}'+req.path,data=payload,headers={'Content-Type':'application/json'}) as r:
   out=web.StreamResponse(status=r.status,headers={'Content-Type':r.headers.get('Content-Type','application/json')})
   await out.prepare(req)
   async for data in r.content.iter_any():await out.write(data)
   await out.write_eof()
   return out
 finally:busy[i]-=1
app=web.Application(client_max_size=16*1024**2)
app.cleanup_ctx.append(lifespan)
app.router.add_route('*','/{tail:.*}',relay)
web.run_app(app,host='127.0.0.1',port=18510,access_log=None)
