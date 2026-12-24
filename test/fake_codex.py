#!/usr/bin/env python3
"""A Codex that nobody is signed in to. FAKE_CODEX says how signing in goes: yes, no, never, broken or already."""
import json,os,sys,threading,time
how=os.environ.get('FAKE_CODEX') or (open(sys.argv[0]+'.how').read().strip() if os.path.exists(sys.argv[0]+'.how') else 'yes')
if how=='broken':sys.exit(3)
signed=how=='already'
lock=threading.Lock()
def say(**m):
    with lock:print(json.dumps(m),flush=True)
def finish(ok):
    global signed
    time.sleep(float(os.environ.get('FAKE_CODEX_WAIT','0.6')));signed=ok
    say(method='account/login/completed',params=dict(loginId='1',success=ok,error=None if ok else 'declined'))
for line in sys.stdin:
    d=json.loads(line);i,m=d.get('id'),d.get('method')
    if m=='account/read':say(id=i,result=dict(account=dict(type='chatgpt') if signed else None,requiresOpenaiAuth=True))
    elif m=='account/login/start':
        say(id=i,result=dict(type='chatgpt',loginId='1',authUrl='https://sign-in.example/'))
        if how!='never':threading.Thread(target=finish,args=(how=='yes',),daemon=True).start()
    elif m=='thread/start':say(id=i,result=dict(thread=dict(id='T')))
    elif i is not None:say(id=i,result=dict(data=[]))
