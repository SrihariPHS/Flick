"""Exercise WebKit selects and checkboxes in a disposable Mac test desktop, without a provider.
Run python3 test/exam/web_popup.py there. Optional argument names a prebuilt
exam directory containing Pemba.app and Pemba/{cu3,flick-agent}.
"""
import http.server, json, os, re, select, subprocess, sys, tempfile, threading, time
from pathlib import Path
import run

PAGE = """<!doctype html><meta charset=utf-8><title>Printing</title>
<style>select,button { font-size:18px; margin:18px }</style>
<select aria-label="Copies"><option>Standard<option>Wide</select>
<select id="size" aria-label="Width">
<option>Standard<option>Wider<option>Wide<option>Extra wide<option>Ελληνικά
<option disabled>Grey<option>Duplicate<option>Duplicate
<option>Delete<option>Send<option>Publish<option>Pay<option>Submit
</select><button id="apply">Apply settings</button>
<script>
let LOG=[], S={changes:[],saved:null,other:false}, mode=MODE;
const box=document.getElementById('size');
document.querySelector('select').onchange=()=>S.other=true;
box.onchange=()=>{
  S.changes.push(box.value);
  if(mode==='revert')box.value='Standard';
  if(mode==='replace'||mode==='decoy'){
    const next=box.cloneNode(true);
    next.value=box.value;
    if(mode==='decoy')next.id='different';
    box.replaceWith(next);
  }
};
document.getElementById('apply').onclick=()=>S.saved=document.querySelectorAll('select')[1].value;
</script>"""

CHECKBOX = """<!doctype html><meta charset=utf-8><title>Preferences</title>
<label><input id=width type=checkbox aria-label="Width" checked>Width</label>
<button id=apply>Apply settings</button>
<script>
let LOG=[], S={changes:[],saved:null,other:false}, mode=MODE;
const box=document.getElementById('width');
box.indeterminate=mode==='mixed';
box.onchange=()=>{
  S.changes.push(box.checked);
  if(mode==='remove')box.remove();
  if(mode==='off-mixed')box.indeterminate=true;
};
document.getElementById('apply').onclick=()=>S.saved=box.checked;
</script>"""

def exercise(folder, work, server, mode, value, expected, changes, approval=None):
    checkbox = isinstance(value, bool)
    run.PAGES['settings'] = (CHECKBOX if checkbox else PAGE).replace('MODE', json.dumps(mode))
    worker = run.Worker('Pemba', work, None, None, server.server_port, True)
    worker.file = work / 'state'
    worker.file.unlink(missing_ok=True)
    app = subprocess.Popen([folder/'Pemba.app/Contents/MacOS/Pemba', f'http://127.0.0.1:{server.server_port}/p/settings'],
                           env=dict(os.environ, EXAM_STATE=str(worker.file)))
    worker.pid = app.pid
    try:
        with tempfile.TemporaryDirectory(dir=work) as home:
            relay = subprocess.Popen([folder/'Pemba/flick-agent','mcp',work/'engine.sock',home,str(os.getpid())],
                                     env=dict(os.environ, FLICK_HOME_FOLDER=home, FLICK_DATA=home+'/data'),
                                     stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True,start_new_session=True)
            asks = []
            def call(name, **args):
                request = dict(name=name, arguments=dict(app=str(app.pid), **args))
                print(json.dumps(dict(jsonrpc='2.0',id=1,method='tools/call',params=request)), file=relay.stdin, flush=True)
                deadline = time.monotonic()+12
                while not select.select([relay.stdout],[],[],.02)[0]:
                    assert time.monotonic()<deadline, 'no response'
                    question = Path(home,'ask')
                    if question.exists():
                        asks.append(json.loads(question.read_text())['label'])
                        question.unlink()
                        Path(home,'answer').write_text('yes' if approval=='yes' and asks==[value] else 'no')
                return json.loads(relay.stdout.readline())['result']
            try:
                initial = worker.state(patience=12)['S']
                assert initial == dict(other=False,changes=[],saved=None)
                for _ in range(20):
                    view = call('state')['content'][0]['text']
                    target = re.search(r'(e\d+) (?:PopUpButton|CheckBox) "Width"',view)
                    if target: break
                    time.sleep(.1)
                assert target, view[:200]
                reply = call('act',steps=[dict(set=target[1],value=value),dict(click='Apply settings')])
                if 'no readable items' in reply['content'][0]['text']:
                    call('act',steps=[dict(key='escape')]) # failed builds leave a menu blocking the page timer
                state = worker.state(time.time()+.25,patience=4)['S']
                ok = (state==dict(other=False,changes=changes,saved=expected) and
                      asks==([value] if approval else []) and reply['isError']==(expected is None))
                print('ok' if ok else 'FAIL', mode, value, approval, asks, state,
                      '' if ok else reply['content'][0]['text'][:150], flush=True)
                return ok
            finally:
                relay.terminate()
                relay.wait(timeout=4)
    finally:
        app.terminate()
        app.wait(timeout=4)

def main():
    cases = [('same','Wide','Wide',['Wide']), ('same','Standard','Standard',[]),
             ('replace','Ελληνικά','Ελληνικά',['Ελληνικά']), ('replace','wide','Wide',['Wide']),
             ('decoy','Wide',None,['Wide']), ('revert','Wide',None,['Wide'])]
    cases += [('same',v,None,[]) for v in ['Missing','Wid','Duplicate','Grey']]
    cases += [('same',v,None,[],'no') for v in ['Delete','Send','Publish','Pay','Submit']]
    cases.append(('same','Send','Send',['Send'],'yes'))
    cases += [('same',False,False,[False]), ('same',True,True,[]),
              ('mixed',False,None,[]), ('off-mixed',False,None,[False]), ('remove',False,None,[False])]
    with tempfile.TemporaryDirectory() as temp:
        work = Path(temp).resolve()
        folder = Path(sys.argv[1]).resolve() if len(sys.argv)>1 else work
        if folder==work: run.build(Path(__file__).resolve().parents[2], work, 1)
        server = http.server.ThreadingHTTPServer(('127.0.0.1',0),run.Server)
        threading.Thread(target=server.serve_forever,daemon=True).start()
        engine = subprocess.Popen([folder/'Pemba/cu3'],env=dict(os.environ,CU_ASK='0',CU_SOCK=str(work/'engine.sock')))
        try:
            for _ in range(50):
                if (work/'engine.sock').exists():break
                time.sleep(.05)
            assert engine.poll() is None and (work/'engine.sock').exists()
            results = [exercise(folder,work,server,*case) for case in cases]
            print(sum(results),'of',len(results),'passed')
            return not all(results)
        finally:
            engine.terminate()
            engine.wait(timeout=4)
            server.shutdown()
            server.server_close()

if __name__=='__main__':sys.exit(main())
