"""The layer 1 table, from the saved runs.   python3 report.py [results folder]
Jobs 1 and 2 were run on cu-core ddf6966 (not Edge jobs); the rest on 210c418. Three probe runs that ran while an earlier
batch was still finishing are left out by name below, and were run again (L1e, L1f)."""
import collections, json, os, statistics, sys
# With files named (a new run's), every record in them counts; without, this report's own saved runs.
d = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'results')
FILES = {'L1-ddf6966': lambda r: r['job'].split()[0] in ('1', '2'), 'L1b': lambda r: not r['job'].startswith('known ctrl+n'),
         'L1c': lambda r: not (r['engine'] == 'B' and r['run'].startswith('knownB10-')), 'L1d': lambda r: not r['run'].split('-')[0].endswith(('A1', 'B1')),
         'L1e': lambda r: True, 'L1f': lambda r: True}
G = collections.OrderedDict()
for name, keep in ([(f, lambda r: True) for f in sys.argv[1:]] or [(os.path.join(d, n), k) for n, k in FILES.items()]):
    for line in open(name, encoding='utf-8'):
        r = json.loads(line)
        if keep(r): G.setdefault(r['job'], {'A': [], 'B': []})[r['engine']].append(r)


def cell(v):
    c = collections.Counter(r['result'] for r in v)
    bad = ', '.join(f'{n} {"UNREPORTED" if k == "WRONG, NOT REPORTED" else k}' for k, n in c.items() if k != 'right')
    return f"{c['right']}/{len(v)}" + (f' ({bad})' if bad else ''), f"{statistics.median(r['ms'] for r in v) / 1000:.1f}"


print('| Job | A right | B right | A s | B s |\n|---|---|---|---|---|')
for job, g in sorted(G.items(), key=lambda x: (int(''.join(c for c in x[0].split()[0] if c.isdigit()) or 99), x[0])):
    a, b = cell(g['A']), cell(g['B'])
    print(f'| {job} | {a[0]} | {b[0]} | {a[1]} | {b[1]} |')
