"""Opt-in provider check. Synthetic prior launch. No tool approvals or memory writes."""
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
                send(text="Save how you open it to Safari as a favourite so I can just say open X next time.",focus='',notes='',history='User: Open X\nLocal actions already attempted: Opened x.com in Safari.',activity=dict(siteHost='x.com',siteBrowser='Safari',goal='Open X',outcome='verified'),direct=True,effort='low')
            if 'accessID' in event:
                send(accessID=event['accessID'],allow=False)
            if 'done' in event or 'error' in event:
                print(event)
                assert event['outcome']=='planned'
                plan=event['decision']
                assert plan['route']=='preference' and plan['basis']=='explicit' and plan['browser'].lower()=='safari' and plan['host']=='x.com'
                break
        else:raise RuntimeError('No result')
    finally:
        process.terminate()
        process.wait(timeout=5)
