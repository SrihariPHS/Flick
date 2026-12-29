"""Opt-in live bridge test. No real desktop or computer-use binary is invoked."""
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile

def simulator():
    # A made-up desktop app. The first control silently fails and disappears.
    state='Compact'
    controls={'e1':'Expand timeline'}
    for line in sys.stdin:
        q=json.loads(line)
        if 'id' not in q:continue
        method=q['method']
        if method=='initialize':
            result=dict(protocolVersion=q['params']['protocolVersion'],capabilities=dict(tools={}),
                        serverInfo=dict(name='simulation',version='1'))
        elif method=='tools/list':
            tools=[]
            for name in ['state','act','open']:
                props=dict(app=dict(type='string'))
                if name=='act':props['steps']=dict(type='array',items=dict(type='object'))
                tools.append(dict(name=name,description='Read or operate the simulated desktop. Steps: {click:id}',
                    inputSchema=dict(type='object',properties=props,required=list(props))))
            result=dict(tools=tools)
        elif method=='tools/call':
            args=q['params']['arguments']
            assert args['app'].casefold() in ('tempo studio','test.tempo')
            for step in args.get('steps',[]):
                target=step.get('click')
                if target in ('e1','Expand timeline') and 'e1' in controls:
                    controls={'e2':'View options'}
                elif target in ('e2','View options') and 'e2' in controls:
                    controls={'e3':'Expanded','e4':'Compact'}
                elif target in ('e3','Expanded') and 'e3' in controls:
                    state='Expanded'
                    controls={}
            text='Window: Tempo Studio. Timeline: '+state+'\n'+'\n'.join(
                f'{k} Button "{v}"' for k,v in controls.items())
            with (Path(__file__).parent/'observed').open('a') as f:print(json.dumps([q['params']['name'],state,list(controls)]),file=f)
            result=dict(content=[dict(type='text',text=text)])
        else:result={}
        print(json.dumps(dict(jsonrpc='2.0',id=q['id'],result=result)),flush=True)

def run():
    root=Path(__file__).resolve().parents[1]
    with tempfile.TemporaryDirectory() as name:
        work=Path(name)
        for f in ['agent.py','live.py','claude_lane.py','foreground.py','files.py','cu3.py','bridge.py','ink.py','outcomes.py']:
            shutil.copy(root/f,work/f)
        for file,source in [('cu','#!'+sys.executable+'\n'+Path(__file__).read_text()),
                            ('Foreground','#!/bin/sh\necho 1/2\n')]:
            (work/file).write_text(source)
            (work/file).chmod(0o700)
        env=dict(os.environ,PATH=str(work)+os.pathsep+os.environ['PATH'])
        assert shutil.which('cu',path=env['PATH'])==str(work/'cu')
        p=subprocess.Popen([sys.executable,str(work/'bridge.py')],cwd=work,env=env,start_new_session=True,
                           stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True)
        def send(**data):print(json.dumps(data),file=p.stdin,flush=True)
        try:
            for line in p.stdout:
                event=json.loads(line)
                if event.get('ready'):
                    send(text='Do this Tempo Studio task now.',focus='Old Editor',effort='low',notes='',
                         applications={'tempo studio':'test.tempo','old editor':'test.old'},
                         activity={'goal':'Sort entries in Old Editor'},
                         history='User: Expand the timeline in Tempo Studio.\nUser: Sort entries in Old Editor.\nAssistant: Select an entry first.')
                if 'accessID' in event:send(accessID=event['accessID'],allow=True)
                if 'status' in event:print(event['status'],flush=True)
                if 'done' in event or 'error' in event:
                    print(event.get('outcome'),event.get('done',event.get('error')))
                    records=[json.loads(row) for row in (work/'observed').read_text().splitlines()]
                    print(records)
                    assert any(r[2]==['e2'] for r in records)
                    assert records[-1][:2]==['state','Expanded']
                    assert event.get('outcome')=='verified'
                    return
            raise RuntimeError('Bridge exited before returning a result')
        finally:
            if p.poll() is None:os.killpg(p.pid,signal.SIGTERM)
            p.wait(timeout=5)

if __name__=='__main__':
    if sys.argv[1:]==['mcp']:simulator()
    else:run()
