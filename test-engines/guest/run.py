"""Layer 1: each engine alone. Takes turns A, B, A, B; every run starts from a reset PC with a fresh engine process.
    pythonw run.py OUT.jsonl RUNS "job name" ["job name" ...]      (no names: all jobs; FIRST=k starts numbering at k)"""
import json, os, sys, time, traceback
import lib, web, jobs

out, runs, names = sys.argv[1], int(sys.argv[2]), sys.argv[3:] or list(jobs.JOBS)
sys.stdout = sys.stderr = open(out + '.log', 'a', encoding='utf-8')
lib.once(); web.serve()
first = int(os.environ.get('FIRST', '1'))
with open(out, 'a', encoding='utf-8') as f:
    for name in names:
        for i in range(first, first + runs):
            for k in 'AB':
                try:
                    lib.reset()
                    e = lib.ENGINES[k]()
                    e.call('apps', {})  # both are warm before the clock starts
                    c = jobs.Ctx(e, f'{name.split()[0]}{k}{i}-{int(time.time()) % 100000}')
                    c.extra.update(json.loads(os.environ.get('EXTRA', '{}')))
                    r = jobs.perform(name, c)
                    e.close()
                except Exception:
                    r = {'job': name, 'engine': k, 'run': f'{i}', 'result': 'harness error', 'ms': 0, 'detail': traceback.format_exc()[-800:], 'calls': []}
                f.write(json.dumps(r) + '\n'); f.flush()
                print(name, k, i, r['result'], r['ms'], r['detail'][:200], flush=True)
    lib.reset()
print('FINISHED', flush=True)
