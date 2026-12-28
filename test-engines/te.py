"""From the Mac: put the harness in the test PC and run a script there.
    python3 te.py push                       guest/*.py, flick.exe, cu.exe -> C:\\te  (and Python, the first time)
    python3 te.py go NAME SCRIPT ARGS...     runs guest/SCRIPT there, detached and unseen, writing C:\\te\\out\\NAME
    python3 te.py wait NAME [seconds]        waits for FINISHED, printing new log lines
    python3 te.py pull NAME                  copies C:\\te\\out\\NAME* to $TE_LAB/out"""
import glob, os, sys, time, zipfile, urllib.request
import tepc as lab

HERE = os.path.dirname(os.path.abspath(__file__))
PY = 'python-3.13.1-embed-arm64.zip'


def push():
    share = lab.LAB + '/share'
    if not os.path.exists(share + '/' + PY):
        urllib.request.urlretrieve(f'https://www.python.org/ftp/python/3.13.1/{PY}', share + '/' + PY)
    with zipfile.ZipFile(share + '/pack.zip', 'w', zipfile.ZIP_DEFLATED) as z:
        for f in glob.glob(HERE + '/guest/*.py'): z.write(f, 'guest/' + os.path.basename(f))
        for f in ('flick.exe', 'cu.exe'): z.write(share + '/' + f, f)
    print(lab.run(f'''$ProgressPreference='SilentlyContinue'; New-Item -ItemType Directory -Force C:\\te,C:\\te\\out | Out-Null
Get-Process flick,cu,python,pythonw -EA 0 | Stop-Process -Force; Start-Sleep 1
if(-not (Test-Path C:\\te\\py\\python.exe)){{ iwr http://10.0.2.100/{PY} -OutFile C:\\te\\py.zip -UseBasicParsing; Expand-Archive C:\\te\\py.zip C:\\te\\py -Force }}
Set-Content C:\\te\\py\\python313._pth "python313.zip`n.`nC:\\te\\guest`nimport site"
iwr http://10.0.2.100/pack.zip -OutFile C:\\te\\pack.zip -UseBasicParsing; Expand-Archive C:\\te\\pack.zip C:\\te -Force
Get-FileHash C:\\te\\cu.exe,C:\\te\\flick.exe | %{{$_.Hash.Substring(0,12)+' '+$_.Path}}''', 120))


def go(name, script, *args):
    q = ' '.join('"%s"' % a.replace('"', '\\"') for a in args)
    env = ''.join(f"$env:{k}='{os.environ[k]}'; " for k in ('FIRST', 'EXTRA') if k in os.environ)
    print(lab.run(f"""{env}Remove-Item C:\\te\\out\\{name}*.log -EA 0
Start-Process C:\\te\\py\\pythonw.exe -WorkingDirectory C:\\te -ArgumentList 'C:\\te\\guest\\{script} C:\\te\\out\\{name} {q}'
'started'""", 60))


def wait(name, seconds='540'):
    seen, end = 0, time.time() + float(seconds)
    while time.time() < end:
        t = lab.run(f"Get-Content C:\\te\\out\\{name}.log -Encoding UTF8 -EA 0 | select -Skip {seen}", 30).replace('\r', '')
        lines = [l for l in t.split('\n') if l]
        if lines and not lines[0].startswith('(no answer'):
            seen += len(lines); print('\n'.join(l[:260] for l in lines), flush=True)
            if any(l == 'FINISHED' for l in lines): return
        time.sleep(8)
    print('(still running)')


def pull(name):
    print(lab.run(f"""Get-ChildItem C:\\te\\out\\{name}* | %{{ Invoke-WebRequest "http://10.0.2.100/put?name=$($_.Name)" -Method Post -InFile $_.FullName -UseBasicParsing | Out-Null; $_.Name + ' ' + $_.Length }}""", 120))


def explore(plans, name='ex'):
    """plans: a list of dicts for guest/explore.py"""
    import json
    with open(lab.LAB + '/share/plan.json', 'w') as f: json.dump(plans, f)
    for f in glob.glob(HERE + '/guest/*.py'):
        import shutil; shutil.copy(f, lab.LAB + '/share/' + os.path.basename(f))
    lab.run("foreach($n in 'lib.py','web.py','jobs.py','explore.py','run.py'){ iwr http://10.0.2.100/$n -OutFile C:\\te\\guest\\$n -UseBasicParsing }; iwr http://10.0.2.100/plan.json -OutFile C:\\te\\plan.json -UseBasicParsing", 60)
    go(name, 'explore.py', r'C:\te\plan.json'); wait(name, '150')


if __name__ == '__main__':
    {'push': push, 'go': go, 'wait': wait, 'pull': pull}[sys.argv[1]](*sys.argv[2:])
