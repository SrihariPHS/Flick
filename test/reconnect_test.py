"""A dropped provider connection must continue the request, not end it."""
import json, os, subprocess, sys, tempfile, unittest
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
CODEX='''#!%s
import json,sys
drops=%d;turns=0
# Each release refuses settings that older ones took, one at a time.
for field in ('features.model_catalog_lookup','plugins.'):
    if any(a.startswith(field) for a in sys.argv):sys.exit('Error: unknown configuration field `'+field.rstrip('.')+'` for -c/--config.')
def out(**m):print(json.dumps(m),flush=True)
for line in sys.stdin:
    m=json.loads(line);i=m.get('id');k=m.get('method')
    if k=='initialize':out(id=i,result={})
    elif k=='config/read':out(id=i,error=dict(code=-32600,message='unknown method')) # as an older one says
    elif k=='thread/start':out(id=i,result=dict(thread=dict(id='t%%d'%%i)));thread='t%%d'%%i
    elif k in ('turn/start','turn/steer'):
        if k=='turn/steer':
            assert drops==-1 and m['params']['expectedTurnId']==turn and turns==1
            out(id=i,result={})
        else:
            # Events belong to the thread the turn was started on, as in the real provider.
            thread=m['params']['threadId'];turns+=1;turn='u%%d'%%turns
            out(id=i,result=dict(turn=dict(id=turn)))
            if drops==-1:
                import signal;signal.alarm(20);continue
        if turns<=drops:
            out(method='turn/completed',params=dict(threadId=thread,turn=dict(id=turn,status='failed',error=dict(message=%r))));continue
        answer=dict.fromkeys(%r,'');answer.update(route='answer',placement='none',basis='none',risk='reversible',result='done',reply='Back')
        out(method='item/completed',params=dict(threadId=thread,item=dict(type='agentMessage',text=json.dumps(answer))))
        out(method='turn/completed',params=dict(threadId=thread,turn=dict(id=turn,status='completed')))
'''
class Reconnect(unittest.TestCase):
    def ask(self,drops,error):
        sys.path.insert(0,str(ROOT));import agent
        with tempfile.TemporaryDirectory() as folder:
            # /usr/bin/cu is the serial terminal, not Flick's control engine.
            controls=Path(folder)/'cu'
            controls.write_text('#!'+sys.executable+'\nimport json,sys\nfor line in sys.stdin:\n msg=json.loads(line)\n if "id" in msg: print(json.dumps(dict(id=msg["id"],result=dict(tools=[]))),flush=True)\n')
            controls.chmod(0o755)
            fake=Path(folder)/'codex'
            fake.write_text(CODEX%(sys.executable,drops,error,list(agent.TURN['properties'])));fake.chmod(0o755)
            child=subprocess.Popen([sys.executable,str(ROOT/'bridge.py')],stdin=-1,stdout=-1,text=True,cwd=folder,start_new_session=True,
                                   env=dict(os.environ,TMPDIR=folder,PATH=folder+':/usr/bin:/bin'))
            try:
                seen=[]
                for line in child.stdout:
                    d=json.loads(line);seen.append(d)
                    if d.get('ready'):
                        child.stdin.write(json.dumps(dict(utterance='what is up',text='what is up',focus='',direct=drops==-1,_full=True,effort='low',notes='',history='',activity={}))+'\n');child.stdin.flush()
                    if d.get('done') is not None or d.get('error'):return seen
            finally:
                child.terminate();child.wait();child.stdin.close();child.stdout.close()
    def test_silent_turn_is_steered_in_place(self):
        self.assertEqual(self.ask(-1,'')[-1].get('done'),'Back')
    def test_dropped_stream_continues(self):
        seen=self.ask(1,'stream disconnected before completion')
        self.assertIn('Reconnecting',[d.get('status') for d in seen])
        self.assertEqual(seen[-1].get('done'),'Back')
    def test_other_failures_are_reported(self):
        seen=self.ask(1,'You have hit your usage limit.')
        self.assertTrue(seen[-1].get('failed'));self.assertNotIn('Reconnecting',[d.get('status') for d in seen])
    def test_retries_are_bounded(self):
        seen=self.ask(9,'connection reset')
        self.assertEqual([d.get('status') for d in seen].count('Reconnecting'),3);self.assertTrue(seen[-1].get('failed'))
if __name__=='__main__':unittest.main()
