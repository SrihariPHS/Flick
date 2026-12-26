"""The whole way Flick works in front, on the real screen, with no model. It takes the pointer for half a minute.

python3 test/cu3_front.py FOLDER   where FOLDER holds cu, cu3, Foreground and FlickFixture.app
FLICK_CU3=behind checks Flick's first engine the same way
"""
import json, os, re, subprocess, sys, tempfile, threading, time
from pathlib import Path
root=Path(__file__).resolve().parents[1];sys.path.insert(0,str(root))
made=Path(sys.argv[1]).resolve();APP='FlickFixture';failed=0;NEW=os.environ.get('FLICK_CU3')!='behind' # resting and dragging between spots are new with 3.1
import shutil, foreground
work=Path(tempfile.mkdtemp());LOG=work/'log.json'
for f in root.glob('*.py'):shutil.copy(f,work)
for f in ('cu','cu3','Foreground'):shutil.copy(made/f,work)
def front():return re.findall(r'"([^"]+)"',subprocess.run('lsappinfo info -only bundleid $(lsappinfo front)',shell=True,capture_output=True,text=True).stdout)[-1]
mine=front()
subprocess.run(['pkill','-f',str(made/(APP+'.app'))+'/']);subprocess.run(['open','--env','FLICK_FIXTURE_LOG='+str(LOG),'--env','FLICK_FIXTURE_AT='+os.environ.get('FLICK_FIXTURE_AT',''),str(made/(APP+'.app'))],check=True);time.sleep(1.8)
desktop=foreground.Desktop([str(work/'foreground.py'),str(work/'cu'),str(work/'flag')]);time.sleep(.6)
def tool(name,**args):
    began=time.time();r=desktop.rpc('tools/call',dict(name=name,arguments=dict(app=APP,**args)))
    text='\n'.join(i.get('text','') for i in r.get('content',[]));desktop.notice(text);return text,bool(r.get('isError')),round((time.time()-began)*1000)
def act(*steps):return tool('act',steps=list(steps))
def log():time.sleep(.25);return json.loads(LOG.read_text())
def check(ok,what,detail=''):
    global failed;failed+=not ok;print(('ok   ' if ok else 'FAIL ')+what+('' if ok else '\n     '+str(detail)[:900]),flush=True)
def one(label):return next((k for k,v in desktop.seen.items() if v[1]==label),None)
def where(label):return [int(n) for n in desktop.rpc('flick/where',dict(app=APP,id=one(label) or '')).get('text','').split()]
try:
    view=tool('open');check('PopUpButton' in view[0],f'the window in front is read ({view[2]} ms)',view)
    button=where('Load Data');field=where('Full name');check(len(button)==4 and len(field)==4,'its controls have a place on the screen',(button,field))
    # The picture area starts 332 points right of the window's edge, and the field 16.
    left,top=field[0]-16+332,field[1];spot=lambda x,y:[left+x,top+y]
    o=act(dict(click=spot(100,120)));c=log()['canvas'];downs=[e for e in c if e['kind']=='down']
    check(len(downs)==1 and abs(downs[0]['x']-100)<4 and abs(downs[0]['y']-120)<8,f'a click on a point of the screen lands there ({o[2]} ms)',(downs,c,o[0][:120]))
    o=act(dict(right_click=spot(60,90)));check([e['kind'] for e in log()['canvas']][-1:]==['right'] or 'right' in [e['kind'] for e in log()['canvas']],'so does a right click',o)
    o=act(dict(double_click=spot(140,60)));check(max(e['clicks'] for e in log()['canvas'])==2,'and a double click',o)
    if NEW:
        for x,y in [(200,150),(54,48),(184,110)]:
            was=len(log()['canvas']);o=act(dict(hover=spot(x,y)));events=log()['canvas'][was:]
            moved=[e for e in events if e['kind']=='move']
            check(not o[1] and moved and abs(moved[-1]['x']-x)<4 and abs(moved[-1]['y']-y)<8 and len(moved)==len(events),
                  f'the pointer rests at {x},{y} without pressing anything',(events[-3:],o[0][:160]))
    was=log()['wheel'];o=act(dict(scroll=spot(100,120),dy=-10));check(log()['wheel']!=was,'a picture can be scrolled',o)
    if NEW:
        was=len(log()['canvas']);o=act(dict(drag=spot(40,60),to=spot(200,160)));d=log()['canvas'][was:]
        check([e['kind'] for e in d if e['kind']!='move'][:1]==['down'] and d[-1]['kind']=='up' and abs(d[-1]['x']-200)<6,'something can be dragged from one point to another',(d[:2],d[-1:],o[0][:200]))
    was=len(log()['canvas']);o=act(dict(drag=[spot(30,40),spot(90,140),spot(210,50)]),dict(set=one('Volume'),value=90));d=log()
    # The test picture never shows a stroke, and that has to be said before anything else runs.
    check(sum(e['kind']=='drag' for e in d['canvas'][was:])>3 and 'drew nothing' in o[0] and d['volume']<80,'a stroke is drawn along its path, and one that leaves nothing stops the rest',(o[0][:200],d['volume']))
    x,y,w,h=button;said=desktop.rpc('flick/point',dict(x=x+w/2,y=y+h/2)).get('text','')
    check(f'control: {one("Load Data")} Button "Load Data"' in said,'what is under the pointer is the same control, with the same ID',said)
    said=desktop.rpc('flick/point',dict(x=left+100,y=top+120)).get('text','');check('app: '+APP in said,'and a picture is known as part of its window',said)
    o=act(dict(click=one('Full name')),dict(key='cmd+a'),dict(type='Ada Lovelace'));check(log()['name']=='Ada Lovelace',f'typing goes where the click put the caret ({o[2]} ms)',o)
    o=act(dict(right_click='Hold here'));check('MenuItem "Archive"' in o[0],f'words that are only drawn open their menu ({o[2]} ms)',o)
    o=act(dict(click='Archive'));check(log()['status']=='Archived','and its item can be chosen',o)
    o=act(dict(click=one('Open Sheet')),dict(wait=700));check('sheet open' in o[0] and 'Sheet field' in o[0],'a dialog that comes up is seen',o)
    o=act(dict(set='Sheet field',value='hi'),dict(click='Confirm Sheet'));check(log()['status']=='Confirmed hi','and answered',o)
    # Somebody goes elsewhere in the middle of the work.
    was=log()['count'];tool('state');threading.Timer(.7,lambda:subprocess.run(['open','-b',mine])).start()
    o=act(dict(wait=1800),dict(click=one('increment')),dict(click=spot(20,20)));check(log()['count']==was and front()==mine,'nothing is pressed once another app comes forward, and it stays in front',(o[0][:300],log()['count'],was,front()))
finally:
    desktop.child.stdin.close()
    try:desktop.child.wait(6)
    except subprocess.TimeoutExpired:desktop.child.kill()
    subprocess.run(['pkill','-f',str(made/(APP+'.app'))+'/']);subprocess.run(['open','-b',mine]);shutil.rmtree(work,ignore_errors=True)
print(f'{failed} failed' if failed else 'all passed');sys.exit(bool(failed))
