"""Drives FlickFixture through cu3.py and the real engine. Run it with test/cu3-test.sh."""
import json, os, re, subprocess, sys, time
sys.path.insert(0,os.path.join(os.path.dirname(os.path.abspath(__file__)),'..'))
import cu3
from foreground import CONTROL, consequence, window_titles, window_change
program,app=sys.argv[1:];LOG=os.environ['FLICK_FIXTURE_LOG']
subprocess.run(['pkill','-f',os.path.realpath(app)+'/']);subprocess.run(['open','-g','--env','FLICK_FIXTURE_UNSEEN=1','--env','FLICK_FIXTURE_LOG='+LOG,app],check=True);time.sleep(1.5)
engine=cu3.Engine(program);windows={};failed=0
# Harmless buttons of the test app stand in for the ones that need a yes.
STOP='^(?:confirm sheet|archive|medium|size$)'
def go(name,yes=None,held=lambda:False,**args):
    began=time.time();r=cu3.behind(dict(id=1,params=dict(name=name,arguments=dict(app='FlickFixture',**args))),engine,windows,window_titles,window_change,STOP,held,yes)['result']
    return r['content'][0]['text'],r['isError'],round((time.time()-began)*1000),(r.get('_meta') or {}).get('flick',{}).get('held')
def act(*steps,**more):return go('act',steps=list(steps),**more)
def log():time.sleep(.2);return json.load(open(LOG))
def check(ok,what,detail=''):
    global failed;failed+=not ok;print(('ok   ' if ok else 'FAIL ')+what+('' if ok else '\n     '+str(detail)[:900]))
def one(label,role=''):
    for line in go('state')[0].splitlines():
        m=CONTROL.match(line)
        if m and m[3]==label and (not role or m[2]==role):return m[1]
def front():return subprocess.run(['lsappinfo','info','-only','name',subprocess.run(['lsappinfo','front'],capture_output=True,text=True).stdout.strip()],capture_output=True,text=True).stdout.strip()
if not engine.ready():print('The engine did not start.');sys.exit(1)
mine=front();view=go('state')
if 'screen is locked' in view[0]:print('The Mac is locked. Unlock it and run this again.');sys.exit(2)
check('PopUpButton' in view[0] and '# window "' in view[0],f'the test app can be read ({view[2]} ms)',view)
check(' (window control)' in view[0],'the native window close button is identified separately from the page',view[0][-600:])
o=act(dict(set='Full name',value='Ada'),dict(set='Size',value='Large'),dict(set='Volume',value=40),dict(set='I agree',value=True));d=log()
check((d['name'],d['size'],d['agree'])==('Ada','Large',True) and abs(d['volume']-40)<1.5,f'a whole form in one call ({o[2]} ms)',o)
box=one('I agree','CheckBox');check(f'{box} CheckBox "I agree" = "1"' in go('state')[0],'a ticked box reads the way the checks know',go('state')[0][:900])
o=act(dict(click='Open Sheet'),dict(set='Sheet field',value='hi'),dict(click='Confirm Sheet'));d=log()
check(d['status']=='Idle' and d['sheetText']=='hi' and o[3]==dict(step=dict(click='Confirm Sheet'),label='Confirm Sheet') and '2 of 3 steps ran' in o[0],'a button in a dialog that opened half-way waits for a yes',o)
check(re.search(r'(?m)^# window ".*sheet open',o[0]),'and the dialog is reported',o[0][:500])
seen={m[1]:(m[2],m[3]) for m in map(CONTROL.match,o[0].splitlines()) if m};risky=o[0].replace('Confirm Sheet','Delete')
check(consequence(dict(steps=[dict(key='return')]),{},risky)=='Delete','Return there would be asked about')
o=act(dict(key='return'));check(o[3] and log()['status']=='Idle','Return is held as well',o)
o=act(dict(click='Confirm Sheet'),yes='Confirm Sheet');check(log()['status']=='Confirmed hi','after a yes it is pressed',o)
o=act(dict(select='Size',value='Medium'));check(o[3] and log()['size']=='Large','an option chosen by a step the checks do not know is held too',o)
o=act(dict(click='Size'),dict(key='escape'));check(not o[3] and log()['size']=='Large','a drop-down whose name would need a yes only opens',o)
o=act(dict(right_click='Context Area'),dict(click='Archive'));check(o[3] and log()['status']=='Confirmed hi','so is an item of a context menu',o)
o=act(dict(click='Archive'),yes='Archive');check(log()['status']=='Archived' and not o[1],'and a yes opens that menu again and presses it',o)
o=act(dict(click='e5'));check('unknown id' in o[0] and '0 of 1' in o[0],'an ID from the other engine presses nothing',o)
o=act(dict(click='Item 640'));check(log()['row']==640 and o[2]<5000,f'a row far down is found by name ({o[2]} ms)',o)
began=time.time();o=act(dict(wait=600),dict(wait=5000),dict(click='Load Data'),held=lambda:time.time()-began>.3)
check('user started speaking' in o[0] or 'may not have finished' in o[0],f'speaking stops it ({o[2]} ms)',o);check(not log()['status'].startswith('Load') and o[2]<4000,'and the rest does not run',o)
o=act(dict(click='Load Data'),dict(wait_for='Loaded'));check(log()['status'].startswith('Loaded'),'it waits for what a step brings up',o)
was=log()['count'];did=cu3.perform(engine,'FlickFixture',[dict(click=one('Load Data')),dict(set='Count',value=was+1)],STOP,front=True)
check((did['kind'],did['ran'],log()['count'])==('lost',0,was),'work in front presses nothing once another app is in front',did)
box=cu3.ask_flick(engine,'where',dict(app='FlickFixture',id=one('Load Data')))
check(re.match(r'-?\d+ -?\d+ \d+ \d+$',box),'a control can be placed on the screen',box)
check(cu3.ask_flick(engine,'where',dict(app='FlickFixture',id='e5'))=='','but not by an ID from the other engine')
check(front()==mine,'your own app stayed in front',(mine,front()))
engine.close();subprocess.run(['pkill','-f',os.path.realpath(app)+'/']);print(f'{failed} failed' if failed else 'all passed');sys.exit(bool(failed))
