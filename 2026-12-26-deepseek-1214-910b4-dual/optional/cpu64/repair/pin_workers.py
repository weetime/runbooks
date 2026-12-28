"""Bind this engine's TP workers to the NPU-local CPUs before model loading."""
import os
from pathlib import Path
import re
import sys
import time

def ranges(node):
    cpus = set()
    for x in Path('/sys/devices/system/node/node%d/cpulist'%node).read_text().strip().split(','):
        a, _, b = x.partition('-')
        cpus.update(range(int(a), int(b or a)+1))
    return cpus

def bind(cid):
    if not re.fullmatch('[a-f0-9]{64}',cid):
        raise ValueError('Invalid container ID')
    buses = ['c1','c2','81','82','01','02','41','42']
    nodes = [int(Path('/sys/bus/pci/devices/0000:%s:00.0/numa_node'%bus).read_text()) for bus in buses]
    if nodes != [3,3,2,2,0,0,1,1]:
        raise ValueError('NPU placement changed')
    masks = [ranges(node) for node in nodes]
    pinned = {}
    until = time.monotonic()+450
    while time.monotonic()<until:
        for p in Path('/proc').glob('[0-9]*'):
            try:
                if not (p/'comm').read_text().startswith(('VLLM::Worker','VllmWorker-')):
                    continue
                cmd = (p/'cmdline').read_bytes().split(b'\0')[0]
                match = re.match(rb'^(?:VLLM::Worker_TP|VllmWorker-)([0-7])(?:_|\s|$)',cmd)
                if not match or cid not in (p/'cgroup').read_text():
                    continue
                rank = int(match.group(1))
                if pinned.get(rank)==p.name:
                    continue
                for thread in (p/'task').iterdir():
                    if cid not in (p/'cgroup').read_text():
                        raise RuntimeError('worker ownership changed')
                    os.sched_setaffinity(int(thread.name),masks[rank])
                if os.sched_getaffinity(int(p.name))!=masks[rank]:
                    raise RuntimeError('failed to bind worker')
                pinned[rank]=p.name
                print(time.time(),rank,p.name,nodes[rank],cmd,flush=True)
            except (FileNotFoundError,ProcessLookupError):
                continue
        if len(pinned)==8:
            return
        time.sleep(0.4)
    raise RuntimeError('not all 8 ranks appeared')

if __name__=='__main__':
    bind(sys.argv[1])
