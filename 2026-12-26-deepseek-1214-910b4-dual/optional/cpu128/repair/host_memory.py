"""Check host memory for a TP8 engine, and release only its clean weight cache."""
import argparse
import json
import math
import os
from pathlib import Path
import time

import os
ROOT = Path(os.environ["MODEL_DIR"])
GIB = 1 << 30


def inventory(root):
    idx = root / 'quant_model_weights.safetensors.index.json'
    files = sorted(set(json.loads(idx.read_text())['weight_map'].values()))
    if len(files) != 83 or any(Path(f).name != f or not f.startswith('quant_model_weights-')
                               or not f.endswith('.safetensors') for f in files):
        raise ValueError('unexpected index')
    paths = [root / f for f in files]
    if any(p.is_symlink() or not p.is_file() or not p.stat().st_size for p in paths):
        raise ValueError('unusable shard')
    return paths


def large_free(data, pagesize):
    order = max(0, int(math.log2(2097152 // pagesize)))
    zones = {}
    for line in data.splitlines():
        fields = line.split()
        if fields[3] != 'Normal':
            continue
        counts = list(map(int, fields[4:]))
        zones[fields[1].rstrip(',')] = sum(n * (pagesize << i)
                                           for i, n in enumerate(counts) if i >= order)
    if not zones:
        raise ValueError('no Normal zones')
    return zones


def release(paths):
    from concurrent.futures import ThreadPoolExecutor

    def advise(path):
        fd = os.open(str(path), os.O_RDONLY | os.O_NOFOLLOW)
        try:
            os.posix_fadvise(fd, 0, 0, os.POSIX_FADV_DONTNEED)
        finally:
            os.close(fd)

    with ThreadPoolExecutor(max_workers=4) as pool:
        list(pool.map(advise, paths))


def snapshot(phase):
    info = {x.split(':')[0]: int(x.split()[1]) / 1048576
            for x in Path('/proc/meminfo').read_text().splitlines()
            if x.split(':')[0] in ('MemAvailable', 'MemFree', 'Cached', 'Mlocked')}
    zones = large_free(Path('/proc/buddyinfo').read_text(), os.sysconf('SC_PAGE_SIZE'))
    print(json.dumps(dict(phase=phase, utc_epoch=time.time(), host=os.uname().nodename,
                          gib=info, normal_order_ge_2MiB_gib={k:v/GIB for k,v in zones.items()})),
          flush=True)
    return info, zones


def main():
    cli = argparse.ArgumentParser()
    cli.add_argument('phase', choices=['observe', 'before', 'loading', 'loaded', 'verify'])
    args = cli.parse_args()
    info, zones = snapshot(args.phase)
    if args.phase in ('before', 'loading', 'loaded'):
        paths = inventory(ROOT)
        release(paths)
        info, zones = snapshot('after-' + args.phase)
    if args.phase in ('observe', 'loading'):
        return
    # Conservative floor per NUMA domain, assuming two ranks per domain.
    # Engram 206 GiB before startup, 128 GiB local allocation margin plus 128 GiB CPU KV, 128 GiB headroom.
    weights = 206 if args.phase == 'before' else 0
    if (len(zones) != 4 or info['MemAvailable'] < weights + 256 + 128
            or min(zones.values()) < (weights + 256) * GIB / 4):
        raise SystemExit('insufficient host memory headroom for this recipe')


if __name__ == '__main__':
    main()
