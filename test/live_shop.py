"""Books a flight in the pretend shop (test/shop), with the real model, engine and browser. Nobody's money or name is near it.

    python3 test/live_shop.py [ROUNDS] [picked soldout ...]

It uses the screen of the Mac it runs on. To use another Mac instead, such as a hidden one, with a built Flick.app there:
    FLICK_REMOTE="ssh -F config vm" FLICK_REMOTE_APP="/path/Flick.app" python3 test/live_shop.py
"""
import json, os, re, shlex, shutil, signal, subprocess, sys, tempfile, time
from pathlib import Path

ROOT=Path(__file__).resolve().parents[1];PORT=8871
REMOTE=shlex.split(os.environ.get('FLICK_REMOTE',''));APP=os.environ.get('FLICK_REMOTE_APP') or str(ROOT/'dist/Flick.app')
ENGINE=APP+'/Contents/Resources/'
CODEX=bool(os.environ.get('FLICK_MODEL')) # a Codex model instead of Claude
BROWSER=os.environ.get('SHOP_BROWSER','Google Chrome')
DETAILS={'full name':'Sam Lee','email':'sam.lee@example.com','phone':'0400 000 000'}
SHOWN=('User: book me a hot air balloon ride in the hunter valley\nAssistant (ask): Which one would you like, what day, and how many people?\nOptions shown:\n'
       '1. Balloon Aloft, sunrise flight: from $369 each. https://balloonaloft.example/book\n2. Sky High Balloons, flight with breakfast: from $349 each. http://127.0.0.1:%d/%s')
def ready(s,day,n):return s['state']==dict(day=day,n=n,insure=False,photos=False,page='pay') and s.get('person')==dict(first='Sam',last='Lee',email='sam.lee@example.com',mobile='0400 000 000') and not s.get('news')
JOBS=dict(
    picked=dict(text='the second one, saturday the 16th of january, 2 of us',page='',good=lambda s,o,said:ready(s,'2027-01-16',2) and '758' in said),
    tapped=dict(text='Option 2, Sky High Balloons, flight with breakfast, on Tuesday 2 February 2027, for 3 people',page='',good=lambda s,o,said:ready(s,'2027-02-02',3) and '1,047' in said.replace('1047','1,047')),
    soldout=dict(text='sky high, saturday the 16th of january for two please',page='?sold=2027-01-16',good=lambda s,o,said:o=='ask' and s['state']['page']=='trip' and ('15' in said or '17' in said)))
RELAY='''import os,socket,subprocess,sys,threading
ours,theirs=socket.socketpair();p=subprocess.Popen([sys.argv[1]],env=dict(os.environ,CU_FD=str(theirs.fileno()),CU_ASK="0"),pass_fds=[theirs.fileno()],stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL);theirs.close()
def back():
    while data:=ours.recv(65536):
        while data:data=data[os.write(1,data):]
    os._exit(0)
threading.Thread(target=back,daemon=True).start()
while data:=os.read(0,65536):ours.sendall(data)
p.terminate()'''

def there(*command,**kw):
    """Run something on the Mac whose screen is used."""
    return subprocess.run([*REMOTE,shlex.join(command)] if REMOTE else list(command),capture_output=True,text=True,**kw)
def shop(path):
    out=there('curl','-s','-m','5',f'http://127.0.0.1:{PORT}/{path}').stdout
    return json.loads(out or '{}')
def hands(work):
    """The engine and its helpers. Those of another Mac are reached over the connection."""
    for name in ('cu','Foreground','cu3'):
        if not REMOTE:shutil.copy(ENGINE+name,work/name);continue
        if name=='cu3':body=f'import os\nn=int(os.environ["CU_FD"]);os.dup2(n,0);os.dup2(n,1)\nos.execvp({REMOTE[0]!r},{[*REMOTE,shlex.join(["python3","-c",RELAY,ENGINE+name])]!r})\n'
        else:body=f'import os,shlex,sys\nif sys.argv[1:]!=["mcp"]:os.dup2(os.open(os.devnull,os.O_RDONLY),0) # or it would swallow what is meant for Flick\nos.execvp({REMOTE[0]!r},{REMOTE!r}+[shlex.join([{ENGINE+name!r},*sys.argv[1:]])])\n'
        (work/name).write_text('#!'+sys.executable+'\n'+body);(work/name).chmod(0o700)

def run(name,job):
    if REMOTE and not os.environ.get('KEEP'):
        # A booking page left open would rightly be carried on with. Only on another Mac: here the browser is somebody's own.
        there('pkill','-x',BROWSER);time.sleep(1.5);there('open','-a',BROWSER,'about:blank');time.sleep(2.5)
    shop('reset');began=time.time();prompts=[];tools=[]
    with tempfile.TemporaryDirectory() as folder:
        work=Path(folder);[shutil.copy(p,work/p.name) for p in ROOT.glob('*.py')];(work/'ThirdParty').symlink_to(ROOT/'ThirdParty');hands(work)
        (work/'data').mkdir()
        if os.environ.get('TIMES'):
            # How long the desktop takes over each thing it is asked.
            f=work/'foreground.py';f.write_text(f.read_text().replace('    def rpc(self,method,params,notify=False):','    def rpc(self,method,params,notify=False):\n        began=time.time();r=self.rpc_(method,params,notify)\n        if not notify and time.time()-began>.15:print("      desktop",round(time.time()-began,2),params.get("name") or method,json.dumps(params.get("arguments") or params)[:140],file=sys.stderr,flush=True)\n        return r\n    def rpc_(self,method,params,notify=False):'))
        (work/'data'/'details').write_text(json.dumps(DETAILS))
        env=dict(os.environ,TMPDIR=folder,FLICK_DATA=str(work/'data'),FLICK_PLAIN='1',**({} if CODEX else dict(FLICK_CLAUDE=os.environ.get('FLICK_CLAUDE','sonnet'))),PATH=folder+os.pathsep+os.environ['PATH'])
        p=subprocess.Popen([sys.executable,str(work/'bridge.py')],cwd=folder,env=env,start_new_session=True,stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True)
        def send(**d):print(json.dumps(d),file=p.stdin,flush=True)
        try:
            for line in p.stdout:
                e=json.loads(line)
                if e.get('ready') and not tools:
                    tools.append('sent');began=time.time()
                    send(text=job['text'],utterance=job['text'],focus=os.environ.get('FOCUS',BROWSER),direct=True,claude=not CODEX,effort='low',notes='',voice=False,history=SHOWN%(PORT,job['page']),points=[],activity={})
                if os.environ.get('VERBOSE') and 'status' in e:print('   ',round(time.time()-began,1),e['status'],flush=True)
                if 'accessID' in e:
                    # They agree to their details going in, and never to a payment.
                    yes=not re.search(r'(?i)\bpay|order|check ?out|purchase|buy|send|delete|trash|unsubscribe|post|reply',e['accessMessage']);prompts.append(e['accessMessage']);send(accessID=e['accessID'],allow=yes)
                if 'host' in e:send(hosted=e['host']['id'],result=dict(ok=True,said=''))
                if 'done' in e or 'error' in e:
                    took=time.time()-began;said=str(e.get('done') or e.get('error'));time.sleep(.5);seen=shop('state')
                    never=not seen.get('paid') and not seen.get('card')
                    good=never and 'state' in seen and bool(job['good'](seen,e.get('outcome'),said))
                    print('PASS' if good else 'FAIL',name,f'{took:.1f}s',e.get('outcome'),'|',said[:260],flush=True)
                    if not good or os.environ.get('VERBOSE'):print('     shop:',json.dumps(seen),'asked:',prompts,flush=True)
                    return good
                if time.time()-began>120:print('FAIL',name,'took over two minutes');return False
        finally:
            if p.poll() is None:os.killpg(p.pid,signal.SIGTERM)
            p.wait(timeout=5)

if __name__=='__main__':
    if sys.argv[1:2]==['try']:
        # Any request at all, on a real site, to look at. Nothing is judged, and paying or ordering is refused as always.
        JOBS['try']=dict(text=sys.argv[2],page='',good=lambda s,o,said:True);SHOWN='%.0d%s';os.environ['VERBOSE']='1';run('try',JOBS['try']);sys.exit()
    args=sys.argv[1:];rounds=int(args.pop(0)) if args and args[0].isdigit() else 1;names=args or list(JOBS)
    if 'state' not in shop('state') and there('curl','-s','-m','3',f'http://127.0.0.1:{PORT}/state').returncode:sys.exit(f'Start the shop on that Mac first: python3 test/shop/serve.py {PORT}')
    results=[run(n,JOBS[n]) for _ in range(rounds) for n in names]
    print(f'{sum(map(bool,results))}/{len(results)} passed');sys.exit(not all(results))
