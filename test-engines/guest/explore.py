"""Try calls by hand:  explore.py OUT calls.json   (calls.json: {"engine":"A","reset":true,"calls":[["open",{...}],...]})"""
import json, sys, time
import lib, web
out, path = sys.argv[1], sys.argv[2]
sys.stdout = sys.stderr = open(out + '.log', 'a', encoding='utf-8')
web.serve()
for plan in json.load(open(path, encoding='utf-8')):
    if plan.get('reset', True): lib.reset()
    e = lib.ENGINES[plan['engine']]()
    for tool, args in plan['calls']:
        if tool == 'sleep': time.sleep(args); continue
        ok, text, ms = e.call(tool, args)
        print(f"=== {plan['engine']} {tool} {json.dumps(args)[:300]} -> {ok} {ms:.0f} ms", flush=True)
        for l in text.split('\n')[:plan.get('lines', 60)]: print('  ' + l[:220])
        time.sleep(0.3)
    print('events', [x for x in web.events][-8:]); web.events.clear()
    e.close()
print('FINISHED')
