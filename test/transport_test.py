"""Exercise the bridge protocol without a provider, real controls or a user profile."""
import json
import os
from pathlib import Path
import select
import shutil
import signal
import subprocess
import sys
import tempfile
import unittest

PROVIDER = """
import json,sys
def emit(**msg):print(json.dumps(msg),flush=True)
for line in sys.stdin:
    msg=json.loads(line)
    method=msg.get('method')
    if method=='initialize':emit(id=msg['id'],result={})
    if method=='config/read':emit(id=msg['id'],result=dict(config=dict(mcp_servers={'their.own':dict(command='x'),'mail':dict(url='y')})))
    if method=='thread/start':
        # Someone's own Codex tools are never within Flick's reach, whichever conversation it is.
        assert msg['params']['config']['mcp_servers']=={'their.own':dict(enabled=False),'mail':dict(enabled=False)} and msg['params']['config']['notify']==[]
        emit(id=msg['id'],result=dict(thread=dict(id='T')))
    if method=='turn/start':
        emit(id=msg['id'],result=dict(turn=dict(id='A')))
        emit(id=42,method='item/tool/call',params=dict(threadId='T',turnId='A',
             tool='flick_mac_act',arguments=dict(app='Synthetic',steps=[dict(click='e1')])))
    if msg.get('id')==42:
        assert msg['result']['success'] is False
        emit(id=43,method='item/tool/call',params=dict(threadId='T',turnId='stale',
             tool='flick_mac_act',arguments=dict(app='Synthetic',steps=[dict(click='e1')])))
    if msg.get('id')==43:
        assert 'error' in msg
        emit(method='turn/completed',params=dict(threadId='T',turn=dict(id='A',status='completed')))
"""
CONTROLS = """
import json,sys,pathlib
if sys.argv[1:]==["trusted"]:sys.exit(0)
for line in sys.stdin:
    msg=json.loads(line)
    if 'id' not in msg:continue
    if msg['method']=='tools/call':pathlib.Path('unexpected').touch()
    tools=[dict(name='act',description='Steps:',inputSchema=dict(type='object'))]
    print(json.dumps(dict(id=msg['id'],result=dict(tools=tools))),flush=True)
"""

class TransportTests(unittest.TestCase):
    def test_denial_and_stale_tool_calls_cannot_dispatch(self):
        with tempfile.TemporaryDirectory() as tmp:
            work=Path(tmp)
            for name in (p.name for p in Path(__file__).resolve().parents[1].glob('*.py')):
                shutil.copy(Path(__file__).resolve().parents[1]/name,work/name)
            for name,body in [('cu',CONTROLS),('codex',PROVIDER),('Foreground','print("1/2")')]:
                file=work/name
                file.write_text('#!'+sys.executable+'\n'+body)
                file.chmod(0o700)
            with subprocess.Popen([sys.executable,'bridge.py'],cwd=tmp,start_new_session=True,
                                  env=dict(PATH=tmp,TMPDIR=tmp,HOME=tmp),stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE,bufsize=0) as proc:
                def send(**request):
                    proc.stdin.write((json.dumps(request)+'\n').encode())
                try:
                    approvals=[]
                    for _ in range(20):
                        self.assertTrue(select.select([proc.stdout],[],[],20)[0])
                        event=json.loads(proc.stdout.readline())
                        if event.get('ready'):
                            send(text='Synthetic request',notes='',focus='Synthetic')
                        if 'accessID' in event:
                            approvals.append(event['accessID'])
                            send(accessID=event['accessID'],allow=False)
                        if 'done' in event:break
                    self.assertEqual(approvals,[42])
                    self.assertEqual(event.get('outcome'),'blocked')
                    self.assertFalse((work/'unexpected').exists())
                finally:
                    if proc.poll() is None:os.killpg(proc.pid,signal.SIGTERM)
