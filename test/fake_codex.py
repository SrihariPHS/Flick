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
    time.sleep(float(os.environ.get('FAKE_CODEX_WAIT','0.6')));signed=ok and how!='unconfirmed'
    say(method='account/login/completed',params=dict(loginId='1',success=ok,error=None if ok else 'declined'))
for line in sys.stdin:
    d=json.loads(line);i,m=d.get('id'),d.get('method')
    if how=='silent':continue
    if m=='account/read' and how in ('error','revoked'):say(id=i,error=dict(message='401 Unauthorized' if how=='revoked' else 'offline'))
    elif m=='account/read' and how=='empty':say(id=i,result=dict(account={},requiresOpenaiAuth=True))
    elif m=='account/read' and how=='race' and i==5:
        signed=True
        say(method='account/login/completed',params=dict(loginId='1',success=True))
        say(id=i,result=dict(account=None,requiresOpenaiAuth=True))
    elif m=='account/read' and how=='malformed':say(id=i,result={})
    elif m=='account/read':
        if how=='elsewhere' and os.path.exists(sys.argv[0]+'.signed'):signed=True
        say(id=i,result=dict(account=dict(type='chatgpt') if signed else None,requiresOpenaiAuth=True))
    elif m=='account/login/start':
        if how=='device' and d['params']['type']=='chatgptDeviceCode':
            say(id=i,result=dict(type='chatgptDeviceCode',loginId='1',verificationUrl='https://sign-in.example/device',userCode='TEST-ONLY'))
            threading.Thread(target=finish,args=(True,),daemon=True).start()
            continue
        if how in ('device','port'):
            say(id=i,error=dict(message='address already in use'));continue
        if how=='stall':continue
        say(id=i,result=dict(type='chatgpt',loginId='1',authUrl='https://sign-in.example/'))
        if how=='died':sys.exit(3)
        if how=='stale':say(method='account/login/completed',params=dict(loginId='other',success=False))
        if how not in ('never','elsewhere','race'):threading.Thread(target=finish,args=(how!='no',),daemon=True).start()
    elif m=='thread/start' and how=='warm':say(id=i,error=dict(message='401 Unauthorized'))
    elif m=='thread/start':say(id=i,result=dict(thread=dict(id='T')))
    elif i is not None:say(id=i,result=dict(data=[]))
