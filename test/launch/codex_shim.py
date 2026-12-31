#!/usr/bin/python3
"""Sits between Flick and the real Codex during a benchmark. Notes when each message passed, never what it said, and
can break the connection on purpose. LAUNCH_TAP is the log, LAUNCH_FAULT a file naming the fault, read at every turn:
  drop      close the connection just after a turn starts, once
  silent:N  hold everything Codex says for N seconds after a turn starts, once
  down      refuse to start
  think:N   never ask Codex. A made-up turn that thinks out loud every 5 seconds for N seconds, then answers.
            Stays until the file is gone, so asking again gets another made-up turn
  mute:N    the same with nothing said until the answer. Both test Flick's patience, not any model
"""
import json,os,subprocess,sys,threading,time
log=os.environ['LAUNCH_TAP'] if 'LAUNCH_TAP' in os.environ else os.path.join(os.path.dirname(os.path.abspath(__file__)),'tap.jsonl')
faults=os.path.join(os.path.dirname(log),'fault')
real=open(os.path.join(os.path.dirname(os.path.abspath(__file__)),'real-codex')).read().strip()
lock=threading.Lock()
def note(way,what):
    with lock,open(log,'a') as f:f.write(json.dumps(dict(at=time.time(),way=way,what=what))+'\n')
def fault(once=False):
    try:said=open(faults).read().strip()
    except OSError:return ''
    if once and said:os.remove(faults)
    return said
note('app','start')
if fault()=='down':note('fault','down');sys.exit(1)
p=subprocess.Popen([real]+sys.argv[1:],stdin=subprocess.PIPE,stdout=subprocess.PIPE)
hold=[0.0]
fake,speak={},threading.Lock()
def tell(**d):
    with speak:sys.stdout.buffer.write((json.dumps(d)+'\n').encode());sys.stdout.buffer.flush()
def made_up(d,kind):
    thread,ident=d['params']['threadId'],'made-up-%d'%len(fake);stop=fake[ident]=threading.Event();item=dict(id='r'+ident,type='reasoning',summary=[],content=[])
    lane='do' in (d['params'].get('outputSchema') or {}).get('properties',{})
    said='The long job finished.'
    text=json.dumps(dict(do=[dict(verb='say',on='',text=said)]) if lane else dict(outcome='answer',done=said))
    def run():
        turn=dict(id=ident,items=[],status='inProgress');base=dict(threadId=thread,turnId=ident)
        tell(id=d['id'],result=dict(turn=turn));tell(method='turn/started',params=dict(threadId=thread,turn=turn))
        tell(method='item/started',params=dict(base,item=item))
        end=time.time()+float(kind.split(':')[1])
        while time.time()<end:
            if stop.wait(min(5,max(0,end-time.time()))):
                note('fault','stopped by Flick');tell(method='turn/completed',params=dict(threadId=thread,turn=dict(turn,status='interrupted')));return
            if kind.startswith('think'):tell(method='item/reasoning/summaryTextDelta',params=dict(base,itemId=item['id'],delta='.',summaryIndex=0))
        answer=dict(id='a'+ident,type='agentMessage',text=text)
        tell(method='item/started',params=dict(base,item=dict(answer,text='')));tell(method='item/agentMessage/delta',params=dict(base,itemId=answer['id'],delta=text))
        tell(method='item/completed',params=dict(base,item=answer));tell(method='turn/completed',params=dict(threadId=thread,turn=dict(turn,status='completed')))
        note('fault','answered')
    threading.Thread(target=run,daemon=True).start()
def out():
    for line in p.stdout:
        wait=hold[0]-time.time()
        if wait>0:time.sleep(wait)
        try:note('codex',json.loads(line).get('method') or 'reply')
        except ValueError:pass
        with speak:sys.stdout.buffer.write(line);sys.stdout.buffer.flush()
    os._exit(0)
threading.Thread(target=out,daemon=True).start()
for line in sys.stdin.buffer:
    try:method=json.loads(line).get('method') or 'reply'
    except ValueError:method='?'
    note('app',method)
    if method=='turn/start' and fault().startswith(('think:','mute:')):
        kind=fault();note('fault',kind);made_up(json.loads(line),kind);continue
    if method=='turn/interrupt' and json.loads(line)['params'].get('turnId') in fake:
        d=json.loads(line);fake[d['params']['turnId']].set();tell(id=d['id'],result={});continue
    p.stdin.write(line);p.stdin.flush()
    if method=='turn/start' and fault() not in ('','down'):
        kind=fault(once=True);note('fault',kind)
        if kind=='drop':time.sleep(.4);p.kill();os._exit(1)
        if kind.startswith('silent:'):hold[0]=time.time()+float(kind[7:])
p.stdin.close();p.wait()
