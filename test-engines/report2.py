"""The layer 2 table.   python3 report2.py [results/L2]"""
import collections, json, os, statistics, sys
f = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'results', 'L2')
G = collections.OrderedDict()
d = os.path.dirname(f)
SINGLES = {f'{k}: {j}' for j in ('note', 'form', 'files') for k in ('A', 'A seen', 'B', 'B opens')}


def leftover(r):
    """In round 9 a stand-in user that never got the front was left typing into what came next: these are left out, and were
    run again (L2b, L2c)."""
    i = r['run'].split('-')[0].lstrip('AB')
    if r.get('error'): return True
    return (i == '10' and r['scenario'] in SINGLES) or (i == '9' and r['scenario'] in ('A opens: s1+s2+s3+s4+s5 front=5', 'B opens: s1+s2+s3+s4+s5'))


OURS = len(sys.argv) == 1  # a new run's file counts whole
for name in ([os.path.join(d, n) for n in ('L2', 'L2b', 'L2c')] if OURS else sys.argv[1:]):
    for line in open(name, encoding='utf-8'):
        r = json.loads(line)
        if not (OURS and name.endswith('L2') and leftover(r)): G.setdefault(r['scenario'], []).append(r)
print('| Scenario | Rounds | All jobs right | Jobs right | Unreported wrong | Rounds another window took the front | Away, median / longest ms | Keys lost / typed | Time s |\n|---|---|---|---|---|---|---|---|---|')
for s, v in G.items():
    jobs = [x for r in v for x in r['results']]
    p = [r['person'] for r in v if r.get('person')]
    away = [q['away_ms'] for q in p if q['times_away']]
    print('|', ' | '.join(map(str, [s, len(v), sum(1 for r in v if r['results'] and all(x['result'] == 'right' for x in r['results'])),
        f"{sum(x['result'] == 'right' for x in jobs)}/{len(jobs)}", sum(x['result'] == 'WRONG, NOT REPORTED' for x in jobs),
        f"{len(away)}/{len(p)}" if p else 'no person', f"{statistics.median(away):.0f} / {max(q['longest_ms'] for q in p)}" if away else ('0' if p else '-'),
        f"{sum(q['lost'] for q in p)}/{sum(q['sent'] for q in p)}" if p else '-', f"{statistics.median(r['ms'] for r in v if 'ms' in r) / 1000:.1f}"])), '|')
print()
C = collections.Counter(); D = {}
for s, v in G.items():
    for r in v:
        if r.get('error'): C[(s, '-', 'scenario did not run')] += 1; D[(s, '-', 'scenario did not run')] = r['error'][-300:]
        for x in r['results']:
            if x['result'] != 'right':
                last = next((c['reply'] for c in x['calls'] if not c['ok']), x['calls'][-1]['reply'] if x['calls'] else str(x.get('error')))
                k = (s, x['job'], x['result']); C[k] += 1; D[k] = x['detail'][:140] + '  ||  ' + last.replace('\n', ' | ')[:260]
for k, n in C.items(): print(f'{n:2} x {k}: {D[k]}')
