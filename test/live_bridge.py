"""Opt-in provider check. Observe only, no approvals for mutations."""
import json, tempfile, subprocess, sys, time, pathlib, os
root=pathlib.Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory() as folder:
    process=subprocess.Popen([sys.executable,str(root/'bridge.py')],cwd=folder,stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True,bufsize=1,start_new_session=True)
    def send(**data):
        print(json.dumps(data),file=process.stdin,flush=True)
    try:
        start=time.monotonic()
        for line in process.stdout:
            event=json.loads(line)
            if event.get('ready'):
                send(text='Check the list of running apps. Is Finder running? Answer yes or no with its bundle identifier. Do not open or switch apps.',focus='',notes='',history='',review=True,effort='low')
            if 'accessID' in event:
                send(accessID=event['accessID'],allow='(apps)' in event['accessMessage'])
            if 'status' in event:print(round(time.monotonic()-start,2),event['status'],flush=True)
            if 'done' in event or 'error' in event:
                print(event.get('outcome'),str(event.get('done',event.get('error')))[:200])
                assert event.get('outcome') in ('verified','observed') and 'com.apple.finder' in event['done'].lower()
                break
        else:raise RuntimeError('No result')
    finally:
        process.terminate()
        process.wait(timeout=5)
