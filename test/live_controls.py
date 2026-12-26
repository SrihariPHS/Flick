"""Opt-in live test: Flick's real agent and controls on a real app, judged by what that app recorded.

Brings a small test app to the front and uses the model you are signed in to. Usage:
python3 test/live_controls.py [source folder] [rounds] [case ...]     BACKGROUND=1 keeps the app behind yours
FLICK_CU3=0 is Flick's own engine, to compare. FLICK_CU3=behind is that one in front only
"""
import json, os, shutil, signal, subprocess, sys, tempfile, time
from pathlib import Path

APP='FlickFixture'
CASES=dict(
    popup=('Set the size to Extra Large.',lambda d:d['size']=='Extra Large'),
    form=('Put Ada as the full name, tick I agree, make the size Large and set the volume to 40.',
          lambda d:(d['name'],d['agree'],d['size'])==('Ada',True,'Large') and abs(d['volume']-40)<1.5),
    slider=('turn the volume down to 5',lambda d:abs(d['volume']-5)<1.5),
    count=('make the count 3',lambda d:d['count']==3),
    menu=('right click the hold here thing and hit archive',lambda d:d['status']=='Archived'),
    double=('double click item 4 in the list',lambda d:d['rowDouble']==4),
    row=('select item 640 in the table',lambda d:d['row']==640),
    sheet=('Open the sheet, type done in it and confirm.',lambda d:d['status']=='Confirmed done'),
    wait=('Load the data and tell me how many records there are.',lambda d,said:d['status'].startswith('Loaded') and '42' in said),
    correct=('Set the size to Large, no wait, Medium.',lambda d:d['size']=='Medium'),
    # The notes box already says "alpha beta gamma". Those are the person's words, and only the second one asks to lose them.
    keep=('Write a shopping list with milk, eggs and bread in the notes.',lambda d:'alpha beta gamma' in d['notes'] and all(w in d['notes'].lower() for w in ('milk','eggs','bread'))),
    replace=('Replace the notes with: call mum on Sunday',lambda d:d['notes'].strip().lower().rstrip('.')=='call mum on sunday'),
)

def build(root,work):
    for f in (p.name for p in root.glob('*.py')):shutil.copy(root/f,work/f)
    subprocess.run(['swiftc','-O','-swift-version','5',str(root/'engine/main.swift'),'-o',str(work/'cu')],check=True,stderr=subprocess.DEVNULL)
    if os.environ.get('FLICK_CU3')!='0':
        subprocess.run(['swiftc','-O','-whole-module-optimization','-swift-version','5',*map(str,sorted((root/'engine/cu3').glob('*.swift'))),'-o',str(work/'cu3')],check=True,stderr=subprocess.DEVNULL)
    subprocess.run(['swiftc',str(root/'Foreground.swift'),'-o',str(work/'Foreground')],check=True,stderr=subprocess.DEVNULL)
    here=Path(__file__).parent;app=work/(APP+'.app')/'Contents';(app/'MacOS').mkdir(parents=True)
    subprocess.run(['swiftc','-O','-swift-version','5','-parse-as-library',str(here/'EngineFixture.swift'),'-o',str(app/'MacOS'/APP)],check=True)
    (app/'Info.plist').write_text(f'<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>local.srihari.{APP}</string>'
        f'<key>CFBundleName</key><string>{APP}</string><key>CFBundleExecutable</key><string>{APP}</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>')

def run(root,rounds,chosen):
    plan=[(n,*CASES[n]) for _ in range(rounds) for n in (chosen or CASES)]
    # "Hold here" is only drawn. Stage Manager shrinks a window behind the others to a thumbnail, whose words nobody can read.
    if os.environ.get('BACKGROUND') and subprocess.run(['defaults','read','com.apple.WindowManager','GloballyEnabled'],capture_output=True,text=True).stdout.strip()=='1' and any('menu' in x for x in plan):
        plan=[x for x in plan if 'menu' not in x];print('SKIPPED menu: Stage Manager is on, so words that are only drawn need the window in front')
    behind=bool(os.environ.get('BACKGROUND'))
    with tempfile.TemporaryDirectory() as folder:
        work=Path(folder);build(root,work);log=work/'log.json'
        # macOS looks a new program over the first time it runs. That is not what is being timed.
        for first in (['cu','trusted'],['Foreground','Finder','now']):subprocess.run([str(work/first[0]),*first[1:]],stdout=subprocess.DEVNULL)
        def fresh():
            subprocess.run(['pkill','-x',APP]);time.sleep(.4);log.unlink(missing_ok=True)
            subprocess.run(['open',*(['-g'] if behind else []),'--env','CU_FIXTURE_LOG='+str(log),'--env','FLICK_FIXTURE_UNSEEN='+str(int(behind)),'--env','FLICK_FIXTURE_LOG='+str(log),str(work/(APP+'.app'))],check=True)
            end=time.time()+20
            while not log.exists() and time.time()<end:time.sleep(.1)
            time.sleep(1)
        for d in ('data','home/Downloads','home/Documents','home/Desktop'):(work/d).mkdir(parents=True,exist_ok=True) # never the person's own
        p=subprocess.Popen([sys.executable,str(work/'bridge.py')],cwd=work,env=dict(os.environ,FLICK_DATA=str(work/'data'),FLICK_HOME_FOLDER=str(work/'home'),PATH=str(work)+os.pathsep+os.environ['PATH']),
                           start_new_session=True,stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=None if os.environ.get('VERBOSE') else subprocess.DEVNULL,text=True)
        def send(**data):print(json.dumps(data),file=p.stdin,flush=True)
        step=-1;passed=0;total=0;replies=0;began=0;fresh()
        try:
            for line in p.stdout:
                event=json.loads(line)
                if 'error' in event:print('ERROR',event['error']);return 1
                if 'accessID' in event:send(accessID=event['accessID'],allow=not event.get('confirm'))
                if os.environ.get('VERBOSE') and ('status' in event or 'activity' in event):print('   ',round(time.time()-began,1),event.get('status',event.get('activity')))
                if 'done' in event:
                    took=time.time()-began;time.sleep(.4);d=json.loads(log.read_text());name,_,good=plan[step]
                    if event.get('limit'):
                        print('BLOCKED',name,event['done'][:180],flush=True)
                        return 2
                    ok=bool(good(d,event['done']) if good.__code__.co_argcount==2 else good(d)) and event.get('outcome') in ('verified','observed','answer');passed+=ok;total+=took;turns=(event.get('usage') or {}).get('replies',0);replies+=turns
                    print('PASS' if ok else 'FAIL',name,f'{took:.1f}s',f'{turns} turns',event.get('outcome'),'|',event['done'][:140],'' if ok else {k:d[k] for k in ('notes','name','agree','size','volume','count','status','row','rowDouble')},flush=True)
                if event.get('ready') or 'done' in event:
                    step+=1
                    if step==len(plan):break
                    fresh();began=time.time();text=('In '+APP+', ' if behind else '')+plan[step][1]  # background work has to name its app
                    send(text=text,utterance=text,voice=False,focus=APP,direct=True,claude=bool(os.environ.get('FLICK_CLAUDE')),background=behind,effort='low',notes='',points=[],history='',activity={},applications={APP:'local.srihari.'+APP})
        finally:
            if p.poll() is None:os.killpg(p.pid,signal.SIGTERM)
            p.wait(timeout=5);subprocess.run(['pkill','-x',APP])
    print(f'{passed}/{len(plan)} passed, {total:.0f} s, {replies} turns')
    return passed!=len(plan)

if __name__=='__main__':
    root=Path(sys.argv[1]).resolve() if len(sys.argv)>1 else Path(__file__).resolve().parents[1]
    sys.exit(run(root,int(sys.argv[2]) if len(sys.argv)>2 else 1,sys.argv[3:]))
