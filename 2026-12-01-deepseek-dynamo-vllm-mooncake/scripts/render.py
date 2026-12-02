#!/usr/bin/env python3
"""Render one GPUStack YAML template using explicit, non-secret values."""
import argparse
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
TOKEN = re.compile(r'<([A-Z][A-Z0-9_]+)>')
SAFE_VALUE = re.compile(r'^[A-Za-z0-9_./:@-]+$')

p = argparse.ArgumentParser()
p.add_argument('template', help='template file name under templates/')
p.add_argument('--values', required=True, type=Path, help='KEY=value file')
p.add_argument('--output', required=True, type=Path)
a = p.parse_args()
name = Path(a.template)
if name.name != a.template or name.suffix != '.yaml':
    p.error('template must be a YAML file name under templates/')
source = (ROOT / 'templates' / name).read_text(encoding='utf-8')
values = {}
for number, raw in enumerate(a.values.read_text(encoding='utf-8').splitlines(), 1):
    line = raw.strip()
    if not line or line.startswith('#'):
        continue
    key, sep, val = line.partition('=')
    if not sep or not re.fullmatch(r'[A-Z][A-Z0-9_]+', key) or not SAFE_VALUE.fullmatch(val):
        p.error(f'invalid entry at line {number}; use KEY=value with no quotes or spaces')
    if key in values:
        p.error(f'duplicate variable: {key}')
    values[key] = val
needed = set(TOKEN.findall(source))
missing = sorted(needed - values.keys())
if missing:
    p.error('missing values: ' + ', '.join(missing))
result = TOKEN.sub(lambda m: values[m.group(1)], source)
a.output.parent.mkdir(parents=True, exist_ok=True)
a.output.write_text(result, encoding='utf-8')
print(f'Rendered {name} -> {a.output}')
