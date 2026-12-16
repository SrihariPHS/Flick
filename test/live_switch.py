"""Opt-in test of two tasks on one real provider connection with no desktop access."""
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile

root=Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory() as folder:
    p=subprocess.Popen([sys.executable,str(root/'bridge.py')],cwd=folder,start_new_session=True,
                       stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True)
    def send(**data):print(json.dumps(data),file=p.stdin,flush=True)
    count=0
    try:
        for line in p.stdout:
            event=json.loads(line)
            if event.get('ready'):
                send(text='Explain how to alphabetize a list in Old Editor, in one sentence.',focus='Old Editor',
                     review=True,effort='low',notes='',history='',applications={'old editor':'test.old'})
            if 'accessID' in event:
                send(accessID=event['accessID'],allow=False)
                if count:assert 'old editor' not in event['accessMessage'].casefold()
            if 'done' in event or 'error' in event:
                assert 'error' not in event and not event.get('failed'),event
                count+=1
                if count==1:
                    send(text='do this safari task asap',focus='Old Editor',effort='low',notes='',
                         applications={'safari':'com.apple.Safari'},activity=event.get('activity',{}),
                         history='User: Alphabetize the list in Old Editor.\nAssistant: '+event['done'])
                    continue
                print(event.get('outcome'),event['done'])
                reply=event['done'].casefold()
                assert 'safari' in reply and 'old editor' not in reply and 'alphabetiz' not in reply
                assert event['outcome'] in ('ask','blocked','partial')
                break
        assert count==2
    finally:
        if p.poll() is None:os.killpg(p.pid,signal.SIGTERM)
        p.wait(timeout=5)
