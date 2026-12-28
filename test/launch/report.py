#!/usr/bin/env python3
"""Sums up what bench.py wrote: python3 test/launch/report.py results.jsonl [more.jsonl]

`false` counts the times Flick said it was done and macOS did not have that app in front with a window on screen."""
import json,statistics,sys
from collections import defaultdict
g=defaultdict(list)
for f in sys.argv[1:]:
    for l in open(f):
        r=json.loads(l);t=r['text']
        for n in ('calculator','chess','chrome'):
            if r['suite'] in ('one-shot','fresh-flick') and n in t:t=t.replace(n,'{app}')
        g[r['suite'],t,r['state'] if r['app'] else '',r.get('note','') if r['suite']=='after-pause' else '',r['label']].append(r)
print('%-12s %-32s %-5s %-7s %6s %8s %8s %7s'%('suite','request','app','build','done','median','worst','model')+'  false')
for (suite,text,state,note,label),rows in sorted(g.items()):
    ok=[r for r in rows if r.get('verified') and r.get('outcome')=='verified'];t=[r['total'] for r in ok if 'total' in r]
    print('%-12s %-32s %-5s %-7s %3d/%-2d %8s %8s %4d/%-2d %5d %s'%(suite,text[:32],state,label,len(ok),len(rows),*(['%.2fs'%statistics.median(t),'%.2fs'%max(t)] if t else ['-','-']),sum(r.get('route')=='model' for r in rows),len(rows),sum(r.get('outcome')=='verified' and not r.get('verified') for r in rows),note))
