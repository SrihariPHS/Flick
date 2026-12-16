"""Opt-in voice steering check with synthetic text and no tool approvals."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile

root=Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory() as folder:
    p=subprocess.Popen([sys.executable,str(root/'bridge.py')],cwd=folder,stdin=subprocess.PIPE,
                       stdout=subprocess.PIPE,text=True,bufsize=1,start_new_session=True)
    def send(**data):
        print(json.dumps(data),file=p.stdin,flush=True)
    updated=accepted=False
    try:
        for line in p.stdout:
            event=json.loads(line)
            if event.get('ready'):
                send(text='In chat only, translate good morning into French. Return just the translation.',
                     voice=True,review=True,effort='low',focus='',notes='',history='')
            if 'accessID' in event:send(accessID=event['accessID'],allow=False)
            if event.get('steerable') and not updated:
                updated=True
                send(steer=True,voice=True,text='Actually Spanish instead. Just the translation.')
            if event.get('steered'):accepted=True
            if 'done' in event or 'error' in event:
                print('Update accepted:',accepted,'Outcome:',event.get('outcome'),'Reply:',event.get('done'))
                assert accepted and 'buenos días' in event.get('done','').lower() and event['outcome']=='reply'
                break
        else:raise RuntimeError('No result')
    finally:
        p.terminate()
        p.wait(timeout=5)
