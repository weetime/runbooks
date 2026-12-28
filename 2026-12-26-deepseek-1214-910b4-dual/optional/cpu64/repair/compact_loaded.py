"""One pass only on low P NUMA domains when the loaded check fails."""
from host_memory import snapshot,GIB
from pathlib import Path
import subprocess,os
if os.environ.get("ALLOW_COMPACT") != "1":
    raise SystemExit("NUMA compaction disabled")
def ready():
    if os.environ["KUBE_CONTEXT"] == "standalone": return
    subprocess.run(['kubectl','--context',os.environ["KUBE_CONTEXT"],'--request-timeout=8s','get','--raw=/readyz'],check=True)
    print()
for n in range(4):
    info,zones=snapshot('verify-'+str(n))
    assert len(zones)==4 and info['MemAvailable']>320
    if zones[str(n)]>=48*GIB:continue
    ready()
    Path(f'/sys/devices/system/node/node{n}/compact').write_text('1\n')
    ready()
