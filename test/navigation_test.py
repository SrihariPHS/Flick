"""A disposable browser and chat app. No real windows, profile or provider by default."""
import json,os,select,shutil,signal,subprocess,sys,tempfile,time,unittest
from pathlib import Path

CONTROLS=r'''
import json,sys
if sys.argv[1:]==["trusted"]:sys.exit(0)
selected=False
for line in sys.stdin:
    m=json.loads(line)
    if 'id' not in m:continue
    result={}
    if m['method']=='tools/list':
        result['tools']=[dict(name=n,description='Steps:',inputSchema=dict(type='object')) for n in ('act','open','state')]
    if m['method']=='tools/call':
        name=m['params']['name'];a=m['params']['arguments']
        app=a.get('app','').lower()
        if name in ('act','open'):
            with open('actions','a') as f:print(json.dumps([name,app,a.get('steps')]),file=f)
            if a.get('steps')==[{'click':'e8'}] and app=='whatsapp':selected=True
        text='# window "Tutorial - YouTube"\ne1 Button "Play"' if app=='safari' else '# window "WhatsApp"\ne7 Button "River Club"\ne8 Button "Harbour Club"'
        if selected:text+='\n# window "Harbour Club"\ne9 Heading "Harbour Club"\ne10 TextArea "Message"'
        if name=='point':text='app: Safari (in front)\ncontrol: e2 Link "Harbour Club"'
        if name=='selection':text=''
        if name=='where':text='1 2 3 4'
        result=dict(content=[dict(type='text',text=text)])
    print(json.dumps(dict(id=m['id'],result=result)),flush=True)
'''
PROVIDER=r'''
import json,sys,time
def emit(**data):print(json.dumps(data),flush=True)
for line in sys.stdin:
    m=json.loads(line);method=m.get('method')
    if method=='initialize':emit(id=m['id'],result={})
    if method=='config/read':emit(id=m['id'],result=dict(config=dict(mcp_servers={'their.own':dict(command='x'),'mail':dict(url='y')})))
    if method=='thread/start':
        if m['id']==40:time.sleep(.12)
        emit(id=m['id'],result=dict(thread=dict(id='C' if 'evaluator' in m['params'].get('baseInstructions','') else 'T')))
    if method=='turn/start' and m['params']['threadId']=='C':
        emit(id=m['id'],result=dict(turn=dict(id='B')))
        emit(method='item/completed',params=dict(threadId='C',item=dict(type='agentMessage',text=json.dumps(dict(verdict='yes',note='',tell='')))))
        emit(method='turn/completed',params=dict(threadId='C',turn=dict(id='B',status='completed')));continue
    if method=='turn/start':
        with open('prompt','w') as f:f.write(m['params']['input'][0]['text'])
        emit(id=m['id'],result=dict(turn=dict(id='A')))
        steps=[dict(verb='click',on='e8',text=''),dict(verb='done',on='Harbour Club',text='Opened Harbour Club')]
        emit(method='item/agentMessage/delta',params=dict(threadId='T',turnId='A',delta=json.dumps({'do':steps})))
'''

class Navigation(unittest.TestCase):
    def run_case(self,deny=False,real=False,cells=False):
        with tempfile.TemporaryDirectory() as tmp:
            work=Path(tmp)
            for name in (p.name for p in Path(__file__).resolve().parents[1].glob('*.py')):
                shutil.copy(Path(__file__).resolve().parents[1]/name,work/name)
            files={'cu':CONTROLS,'Foreground':'print("1/2")'}
            if cells:files['cu']=CONTROLS.replace('e7 Button',r'e5 Heading "Chats"\ne7 Cell[r1,c1]').replace('e8 Button','e8 Cell[r2,c1]')
            if not real:files['codex']=PROVIDER
            for name,body in files.items():
                path=work/name;path.write_text('#!'+sys.executable+'\n'+body);path.chmod(0o700)
            env=dict(os.environ,PATH=tmp+os.pathsep+os.environ['PATH']) if real else dict(PATH=tmp,TMPDIR=tmp,HOME=tmp)
            with subprocess.Popen([sys.executable,'bridge.py'],cwd=tmp,env=env,start_new_session=True,
                    stdin=subprocess.PIPE,stdout=subprocess.PIPE,bufsize=0) as p:
                def send(**data):p.stdin.write((json.dumps(data)+'\n').encode())
                first=None
                try:
                    for i in range(60):
                        self.assertTrue(select.select([p.stdout],[],[],20)[0])
                        event=json.loads(p.stdout.readline())
                        if os.environ.get("TRACE_NAV"):print(event,flush=True)
                        if event.get('ready'):
                            start=time.monotonic()
                            text="Zoom out of this window, your YouTube window, don't make it full screen, and then open WhatsApp and then open WhatsApp, open it to this chat in WhatsApp."
                            send(utterance=text,text=text,focus='Safari',points=[[23,50]],direct=True,voice=True,notes='',history='',applications={'whatsapp':'net.whatsapp'})
                        if 'accessID' in event:
                            if first is None:first=time.monotonic()-start
                            send(accessID=event['accessID'],allow=not deny and not event.get('confirm'))
                        if 'done' in event:break
                    actions=(work/'actions')
                    if deny:
                        self.assertFalse(actions.exists())
                        self.assertEqual(event.get('outcome'),'blocked');return
                    if real:print(first,time.monotonic()-start,event.get('outcome'),actions.read_text(),flush=True)
                    elif cells:
                        self.assertFalse((work/'prompt').exists())
                        if os.environ.get('TRACE_NAV'):print('timing',first,time.monotonic()-start)
                    else:
                        prompt=(work/'prompt').read_text()
                        self.assertIn('e2 Link',prompt);self.assertIn('e8 Button',prompt)
                        self.assertIn('cmd+-',prompt)
                    self.assertEqual([json.loads(s) for s in actions.read_text().splitlines()],
                        [['act','safari',[{'key':'cmd+-'}]],['open','whatsapp',None],['act','whatsapp',[{'click':'e8'}]]])
                    self.assertIn(event.get('outcome'),('verified','observed'))
                finally:
                    if p.poll() is None:os.killpg(p.pid,signal.SIGTERM)
                    p.wait(timeout=4)
    def test_navigation(self):self.run_case()
    def test_exact_cell(self):self.run_case(cells=True)
    def test_denied(self):self.run_case(deny=True)

if __name__=='__main__':
    if sys.argv[1:]==['--live-model']:Navigation().run_case(real=True)
    else:unittest.main()
