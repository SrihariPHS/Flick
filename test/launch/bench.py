#!/usr/bin/env python3
"""Times real launches in the real app: Flick's shortcut, typed words, Return, then macOS itself says when the app asked
for is in front with a window. Flick runs with its own home folder, so your history and settings are left alone.

  python3 test/launch/bench.py --app ~/Applications/Flick.app --label before --suite launch --out results.jsonl

It takes over the keyboard. Don't use the Mac while it runs. The Flick you had open is put back at the end.
"""
import argparse,datetime,json,os,plistlib,re,shutil,signal,subprocess,sys,tempfile,time
HERE=os.path.dirname(os.path.abspath(__file__))
CHROME,CALC,CHESS,NOTES='com.google.Chrome','com.apple.calculator','com.apple.Chess','com.apple.Notes'
def sh(*a,**k):return subprocess.run(a,capture_output=True,text=True,**k)
class Drive:
    def __init__(s,path):s.p=subprocess.Popen([path],stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True)
    def __call__(s,do,**k):
        s.p.stdin.write(json.dumps(dict(do=do,**k))+'\n');s.p.stdin.flush();return json.loads(s.p.stdout.readline())
class Bench:
    def __init__(s,a):
        s.a=a;s.home=os.path.join(a.work,'home');s.sup=os.path.join(s.home,'Library/Application Support/Flick')
        s.tap=os.path.join(s.home,'.local/bin/tap.jsonl');s.fault=os.path.join(s.home,'.local/bin/fault');s.book=os.path.join(s.sup,'library-v2.json')
        shutil.rmtree(s.home,ignore_errors=True)
        for d in (s.sup,os.path.join(s.home,'Library/Preferences'),os.path.dirname(s.tap)):os.makedirs(d)
        real=shutil.which('codex')
        with open(os.path.join(os.path.dirname(s.tap),'real-codex'),'w') as f:f.write(real)
        shutil.copy(os.path.join(HERE,'codex_shim.py'),os.path.join(os.path.dirname(s.tap),'codex'))
        # The person's own choices of model and speed, with nothing they said or approved.
        got=sh('defaults','export','local.srihari.Flick','-').stdout
        prefs=plistlib.loads(got.encode()) if got else {}
        keep={k:prefs[k] for k in ('allowComputerUseApps','model','fast','adaptive','effort','claude','welcomed','hadControl') if k in prefs}
        keep.update(welcomed=True,allowComputerUseApps=True,pillOpen=False,notchLink=False)
        with open(os.path.join(s.home,'Library/Preferences/local.srihari.Flick.plist'),'wb') as f:plistlib.dump(keep,f)
        s.drive=Drive(a.drive);s.n=0
    def start(s):
        s.stop()
        t=s.began=time.time()
        sh('open','-n','-g','--env','CFFIXED_USER_HOME='+s.home,'--env','CODEX_HOME='+os.path.expanduser('~/.codex'),s.a.app)
        while not s.drive('state',app='').get('flick'):
            if time.time()-t>15:raise SystemExit('Flick did not start')
            time.sleep(.05)
        return time.time()-t
    def stop(s):
        s.drive('quit',app='local.srihari.Flick',limit=8)
        while sh('pgrep','-x','Flick').stdout.strip():time.sleep(.1)
    def clean(s):
        """As if nothing had been asked yet, so one failure doesn't colour the next case."""
        s.stop()
        for f in os.listdir(s.sup):
            if f.endswith('.json'):os.remove(os.path.join(s.sup,f))
    def taps(s,since,until=1e12):
        try:rows=[json.loads(x) for x in open(s.tap)]
        except OSError:return []
        return [r for r in rows if since<=r['at']<=until]
    def ready(s,limit=40):
        """Until Codex has answered its set-up and gone quiet."""
        end=time.time()+limit
        while time.time()<end:
            r=s.taps(s.began)
            if any(x['what']=='thread/started' or x['way']=='codex' for x in r) and time.time()-r[-1]['at']>2.5:return True
            time.sleep(.2)
        return False
    def entries(s):
        try:return json.load(open(s.book)).get('entries',[])
        except (OSError,ValueError):return []
    def waiting(s):
        """The paused task Flick is holding, which it keeps even through a restart."""
        try:return json.load(open(s.book)).get('checkpoint') or ''
        except (OSError,ValueError):return ''
    def ask(s,text,app=None,state='warm',limit=25,suite='',note='',settle=.6,fault=None,during=None,keep=False):
        """One request, start to finish. `app` is what should end up in front; None means nothing should."""
        if app and state=='cold':
            if not s.drive('quit',app=app,limit=10)['gone']:return s.save(dict(text=text,suite=suite,error='would not quit first'))
        if not keep and s.waiting():s.clean();s.start();s.ready()
        s.drive('front',app='com.apple.finder',limit=3);time.sleep(settle)
        was=s.drive('state',app=app or '')
        held=s.waiting()
        if fault:open(s.fault,'w').write(fault)
        seen={e['id'] for e in s.entries()}
        row=dict(at=datetime.datetime.now().isoformat(timespec='milliseconds'),label=s.a.label,suite=suite,text=text,app=app,state=state,note=note,fault=fault,wasRunning=was['running'])
        got=s.drive('ask',text=text,limit=5);row.update(got)
        if 'error' in got:
            # Where it stopped and what was on screen, then whether pressing again is enough. It stays a failure either way.
            shot=os.path.join(s.a.work,'miss-%d.png'%int(time.time()));sh('screencapture','-x',shot)
            row.update(stage='before typing' if 'shown' not in got else 'typing',shows=s.drive('text')['text'][:12],front=s.drive('state',app='')['front'],screenshot=shot)
            row['secondPress']=s.drive('ask',text='x',send=False,limit=5).get('error','row opened')
            return s.save(row)
        sent=got['sent']
        if during:row['during']=during(sent)
        if app:row.update(s.drive('watch',app=app,since=sent,limit=3))
        done,looked,halted=None,0,''
        while time.time()<sent+limit:
            new=[e for e in s.entries() if e['id'] not in seen]
            if new:done=min(new[0]['date']+978307200,time.time());break
            # A pause isn't always written down, so read the pill too. One that was there already says nothing about this.
            if not held and time.time()-sent>.8 and time.time()-looked>.3:
                looked=time.time();halted=next((x for x in s.drive('text')['text'] if x.startswith('Paused')),'')
                if halted:row.update(outcome='paused',answer=halted,stopped=time.time()-sent);break
            time.sleep(.01)
        if done:row.update(done=done-sent,outcome=new[0]['state'],answer=new[0]['detail'][:200])
        elif not halted:row.update(outcome='no answer',stage='after Return',shows=s.drive('text')['text'][:12])
        if app and 'open' not in row:row.update(s.drive('watch',app=app,since=sent,limit=time.time()-sent+.3))
        taps=s.taps(sent,done or 1e12);turns=[t for t in taps if t['what']=='turn/start']
        row.update(route='model' if turns else 'local',turns=len(turns),tools=sum(t['what']=='item/tool/call' for t in taps))
        end=s.drive('state',app=app or '')
        row['front']=end['front']
        if held:row['pausedTaskKept']=s.waiting()==held
        if app:
            row['verified']=end['running'] and end['window'] and end['front']==app
            if row['verified'] and 'open' in row and done:row['total']=max(row['open'],row['done'])
        else:row['verified']=end['front']=='com.apple.finder'
        return s.save(row)
    def save(s,row):
        s.n+=1;row.pop('sent',None)
        row={k:round(v,3) if isinstance(v,float) else v for k,v in row.items()}
        with open(s.a.out,'a') as f:f.write(json.dumps(row,ensure_ascii=False)+'\n')
        t=row.get('total');print(row.get('at','')[11:19],row.get('state','')[:5].ljust(5),row.get('route','-').ljust(5),('%.2fs'%t if t else '  -  '),'open',row.get('open'),'done',row.get('done'),row.get('outcome',row.get('error')),'|',row['text'],'|',(row.get('answer') or '')[:90],flush=True)
        return row
# The words people actually send.
ONE=['open {}','open {} ofr me','can you open up {} pls','opne {}']
def launch(b):
    for r in range(b.a.rounds):
        for name,app in (('calculator',CALC),('chess',CHESS)):
            for w in ONE:b.ask(w.format(name),app,'cold',suite='one-shot')
        for i,w in enumerate(ONE):b.ask(w.format('chrome'),CHROME,'cold' if i==0 and r==0 else 'warm',suite='one-shot')
def fresh(b):
    for r in range(b.a.rounds):
        for w in ONE:
            b.clean();row=b.start();b.ask(w.format('calculator'),CALC,'cold',suite='fresh-flick',note='Flick started %.2fs before'%row,settle=.3)
def repeat(b):
    b.ask('open calculator',CALC,'cold',suite='repeat')
    for i in range(4):b.ask('open calculator',CALC,'warm',suite='repeat',note='again %d'%(i+1))
    for text,app in (('open it again',CALC),('now chess',CHESS),('and the next one',None)):
        b.ask(text,app,'warm',suite='continue',note='next action not named' if not app else '')
def paused(b):
    """A request the model couldn't take, then an ordinary launch in the same Flick."""
    for r in range(b.a.rounds):
        b.clean();b.start();b.ready()
        b.ask('what is the tallest mountain in wales',None,suite='after-pause',note='sets up the pause')
        for w in ('open calculator','open chess'):b.ask(w,CALC if 'calc' in w else CHESS,'cold',suite='after-pause',keep=True)
        b.start();b.ready();b.ask('open calculator',CALC,'cold',suite='after-pause',note='Flick restarted, pause kept',keep=True)
        b.clean()
def beside(b):
    """More of the same: the paused task must still be there, and still be what Resume goes on with."""
    b.clean();b.start();b.ready()
    b.ask('what is the tallest mountain in wales',None,suite='beside-pause',note='sets up the pause')
    for w,app,state in (('can you open up calculator pls',CALC,'cold'),('open calculator',CALC,'warm'),('opne chess',CHESS,'cold')):b.ask(w,app,state,suite='beside-pause',keep=True)
    b.ask('resume',None,suite='beside-pause',note='goes on with the paused task',keep=True)
    b.clean()
def long(b):
    """Work that outlasts Flick's 45 seconds of patience, with a stand-in for the model. Kept apart from launch times."""
    for kind,limit in (('think:75',130),('mute:75',200)):
        b.clean();b.start();b.ready()
        t=time.time();b.ask('plan a week of dinners for four people',None,suite='long',fault=kind,limit=limit,note='stand-in model')
        os.remove(b.fault)
        print('   ',[(round(x['at']-t),x['what']) for x in b.taps(t) if x['way']=='fault' or x['what'] in ('turn/start','turn/interrupt','start')],'pill:',b.drive('text')['text'][:6],flush=True)
    b.clean()
def broken(b):
    """Codex dies under a request, or can't start at all. A launch must still work, and the next request must be taken."""
    b.clean();b.start();b.ready()
    b.ask('plan a week of dinners for four people',None,suite='broken',fault='drop',limit=40,note='connection dropped')
    b.ask('open calculator',CALC,'cold',suite='broken',keep=True,note='after the drop')
    b.clean();open(b.fault,'w').write('down');b.start();time.sleep(3)
    b.ask('open calculator',CALC,'cold',suite='broken',keep=True,note='Codex never starts')
    b.ask('plan a week of dinners for four people',None,suite='broken',keep=True,limit=40,note='Codex never starts')
    if os.path.exists(b.fault):os.remove(b.fault)
    b.clean()
def stop(b):
    """Stop, then the next request."""
    b.clean();b.start();b.ready()
    def halt(sent):
        time.sleep(3);b.drive('stopall');return 'stopped after 3 s'
    b.ask('plan a week of dinners for four people',None,suite='stop',fault='think:60',limit=20,during=halt,note='stand-in model')
    os.remove(b.fault)
    b.ask('open calculator',CALC,'cold',suite='stop',keep=True,note='after Stop')
    b.clean()
def row(b):
    """Only whether the typing row takes the keyboard, many times, right after a launch."""
    b.clean();b.start();b.ready()
    for i in range(b.a.rounds):b.ask('open calculator' if i%2 else 'open chess',CALC if i%2 else CHESS,'warm',suite='row',settle=(.6,.3,.1,1.5)[i%4],note='settle %.1f'%(.6,.3,.1,1.5)[i%4])
SUITES=dict(row=row,long=long,broken=broken,stop=stop,beside=beside,paused=paused,launch=launch,fresh=fresh,repeat=repeat)
if __name__=='__main__':
    p=argparse.ArgumentParser();p.add_argument('--app',default='~/Applications/Flick.app');p.add_argument('--label',default='before');p.add_argument('--suite',default='launch');p.add_argument('--rounds',type=int,default=1);p.add_argument('--out',default='launch-results.jsonl');p.add_argument('--work',default='');p.add_argument('--drive',default='')
    a=p.parse_args();a.app=os.path.abspath(os.path.expanduser(a.app));a.out=os.path.abspath(a.out)
    a.work=a.work or os.path.join(os.path.realpath(tempfile.gettempdir()),'flick-launch-bench')
    os.makedirs(a.work,exist_ok=True)
    if not a.drive:
        a.drive=os.path.join(a.work,'drive')
        if subprocess.run(['swiftc','-O',os.path.join(HERE,'Drive.swift'),'-o',a.drive]).returncode:sys.exit(1)
    b=Bench(a);mine=b.drive('state',app='').get('path');had={x for x in (CHROME,CALC,CHESS) if b.drive('state',app=x)['running']}
    try:
        for suite in a.suite.split(','):
            print('==',suite,a.label);b.clean();b.start()
            if suite!='fresh' and not b.ready():print('Codex never became ready')
            SUITES[suite](b)
    finally:
        b.stop()
        for x in (CHROME,CALC,CHESS):
            if x not in had:b.drive('quit',app=x,limit=10)
        if mine:sh('open','-g',mine)
