#!/usr/bin/env python3
"""Runs the duel on a throwaway Mac, so that both assistants can work in the window in front and nobody's screen is touched.

On this Mac:     python3 test/exam/guest.py serve KEYFILE            answers for `claude`, so no sign-in ever goes to the other Mac
On the other:    this same file, linked as `claude` and `codex`      hands its words over, and nothing else. FLICK_GUEST=address:port:key
A model there can only be spoken to. What it may be started with is checked here: no tools of its own, no files, no settings of the person's.
Codex can run commands, so it is not handed over at all: over there `codex` only says it is ready, for a Flick that thinks with Claude.
Flick's careful way gives Claude the `cu` tools. Those run on the other Mac, which calls here a second time for them.
Both lines come in through ssh -R, so nothing here listens to the network.
"""
import hmac, json, os, secrets, signal, socket, subprocess, sys, tempfile, threading, time
PORT=18795;HERE=os.path.abspath(__file__);WAITING={}
VALUE={'--model','--effort','--settings','--input-format','--output-format','--json-schema','--system-prompt','--append-system-prompt','--tools','--allowedTools','--setting-sources','--mcp-config','--thinking-display','--max-turns'}
BARE={'-p','--include-partial-messages','--verbose','--strict-mcp-config','--no-session-persistence'}
def allowed(who,args):
    """What may be started here, or a reason why not."""
    if who!='claude':return 'unknown program'
    got={};i=0
    while i<len(args):
        if args[i] in BARE:got[args[i]]=True;i+=1
        elif args[i] in VALUE and i+1<len(args):got[args[i]]=args[i+1];i+=2
        else:return 'not allowed: '+args[i][:60]
    if '-p' not in got or got.get('--tools') not in ('','WebSearch') or '--strict-mcp-config' not in got:return 'only without tools'
    if got.get('--allowedTools','') not in ('','WebSearch','mcp__cu') or got.get('--setting-sources','')!='':return 'only without tools or settings'
    if got.get('--settings','{"fastMode":false}')!='{"fastMode":false}':return 'only the usual settings'
    return ''
def pump(a,b,done=None):
    """From one to the other until it ends."""
    try:
        while True:
            d=os.read(a,65536)
            if not d:break
            while d:d=d[os.write(b,d):]
    except OSError:pass
    if done:done()
def line(f):
    """The first line and not a byte more: what comes right behind it belongs to whoever is put through."""
    got=bytearray()
    while len(got)<400_000 and not got.endswith(b'\n'):
        d=f.read(1)
        if not d:break
        got+=d
    return bytes(got)
def whole(f,n):
    got=b''
    while len(got)<n:
        d=f.read(n-len(got))
        if not d:break
        got+=d
    return got
def shut(s):
    try:s.shutdown(socket.SHUT_RDWR)
    except OSError:pass
def serve(keyfile):
    key=secrets.token_hex(24)
    with open(os.open(keyfile,os.O_WRONLY|os.O_CREAT|os.O_TRUNC,0o600),'w') as f:f.write(key)
    s=socket.socket();s.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1);s.bind(('127.0.0.1',PORT));s.listen(64);print('serving',PORT,flush=True);empty=tempfile.mkdtemp(prefix='flick-guest-')
    def one(c,at):
        f=c.makefile('rb',buffering=0)
        try:
            c.settimeout(10);q=json.loads(line(f));c.settimeout(None)
            if not hmac.compare_digest(str(q.get('key')),key):c.close();return
            if 'tools' in q: # the other Mac's tools, waiting for whoever will use them
                WAITING[str(q['tools'])]=c;return
            if 'take' in q:
                end=time.monotonic()+10
                while str(q['take']) not in WAITING and time.monotonic()<end:time.sleep(.02)
                o=WAITING.pop(str(q['take']));threading.Thread(target=pump,args=(o.fileno(),c.fileno(),lambda:shut(c)),daemon=True).start()
                pump(c.fileno(),o.fileno());shut(o);return
            no=allowed(q['who'],q['args'])
            if no:print('turned down:',no,flush=True);c.sendall(json.dumps(dict(no=no)).encode()+b'\n');c.close();return
        except (OSError,ValueError,KeyError,TypeError):c.close();return
        args=list(q['args'])
        if '--mcp-config' in args:args[args.index('--mcp-config')+1]=json.dumps(dict(mcpServers=dict(cu=dict(command=sys.executable,args=[HERE,'back',keyfile,str(q['back'])]))))
        env={k:v for k,v in os.environ.items() if not k.startswith(('CLAUDE','ANTHROPIC'))};env.update({k:v for k,v in q.get('env',{}).items() if k in ('MAX_THINKING_TOKENS','CLAUDE_CODE_DISABLE_FAST_MODE')})
        c.sendall(b'{"ok":true}\n');p=subprocess.Popen([q['who'],*args],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,cwd=empty,env=env,start_new_session=True)
        def words(): # each piece says how long it is and an empty one ends the words, so a line that just stops means the program over there was ended
            try:
                while True:
                    n=whole(f,4)
                    if len(n)<4:break
                    n=int.from_bytes(n,'big')
                    if not n:p.stdin.close();continue
                    d=whole(f,n);p.stdin.write(d);p.stdin.flush()
            except (OSError,ValueError):pass
            if p.poll() is None:
                try:os.killpg(p.pid,signal.SIGTERM)
                except OSError:pass
        threading.Thread(target=words,daemon=True).start()
        pump(p.stdout.fileno(),c.fileno());p.wait()
        try:c.shutdown(socket.SHUT_RDWR)
        except OSError:pass
        c.close()
    while True:
        c,at=s.accept();c.setsockopt(socket.IPPROTO_TCP,socket.TCP_NODELAY,1);threading.Thread(target=one,args=(c,at),daemon=True).start()
def call(host,port,**first):
    s=socket.create_connection((host,int(port)),10);s.settimeout(None);s.setsockopt(socket.IPPROTO_TCP,socket.TCP_NODELAY,1);s.sendall(json.dumps(first).encode()+b'\n');return s
def back(keyfile,which):
    s=call('127.0.0.1',PORT,key=open(keyfile).read(),take=which);threading.Thread(target=pump,args=(0,s.fileno(),lambda:shut(s)),daemon=True).start();pump(s.fileno(),1);os._exit(0)
def hand(who,args):
    host,port,key=os.environ['FLICK_GUEST'].split(':');q=dict(who=who,args=args,key=key,env={k:os.environ[k] for k in ('MAX_THINKING_TOKENS','CLAUDE_CODE_DISABLE_FAST_MODE') if k in os.environ})
    if '--mcp-config' in args: # the tools are here, and the one who uses them is over there
        tool=json.loads(args[args.index('--mcp-config')+1])['mcpServers']['cu'];q['back']=secrets.token_hex(8);c=call(host,port,key=key,tools=q['back'])
        subprocess.Popen([tool['command'],*tool.get('args',[])],stdin=c.fileno(),stdout=c.fileno(),stderr=open(os.path.expanduser('~/tool.err'),'a'),env=dict(os.environ,**tool.get('env',{})));c.close()
    s=call(host,port,**q);first=b''
    while not first.endswith(b'\n'):
        d=s.recv(1)
        if not d:break
        first+=d
    no=json.loads(first or b'{"no":"no answer"}').get('no')
    if no:sys.exit(f'{who}: {no}')
    def words():
        try:
            while True:
                d=os.read(0,65536);s.sendall(len(d).to_bytes(4,'big')+d)
                if not d:break
        except OSError:pass
    threading.Thread(target=words,daemon=True).start();pump(s.fileno(),1);os._exit(0)
if __name__=='__main__':
    who=os.path.basename(sys.argv[0])
    if who=='codex':
        for l in sys.stdin:
            q=json.loads(l)
            if 'id' in q and 'method' in q:print(json.dumps(dict(id=q['id'],error=dict(code=-1,message='No Codex on this Mac')) if q['method'].startswith('turn/') else dict(id=q['id'],result=dict(data=[],thread=dict(id='none')))),flush=True)
    elif who=='claude':hand(who,sys.argv[1:])
    elif sys.argv[1]=='serve':serve(sys.argv[2])
    elif sys.argv[1]=='back':back(*sys.argv[2:4])
