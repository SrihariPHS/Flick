"""Exercise the real accessibility engine against only a disposable AppKit process."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import time

ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT))
import live

def exercise(engine,fixture,preview=False):
    with subprocess.Popen([engine,'mcp'],stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True) as engine_proc, \
         subprocess.Popen([fixture]+(["--preview"] if preview else []),stdout=subprocess.PIPE,text=True) as app:
        def rpc(name,**args):
            if app.poll() is not None:raise RuntimeError('Fixture exited')
            call=dict(name=name,arguments=dict(app=str(app.pid),**args))
            print(json.dumps(dict(jsonrpc='2.0',method='tools/call',id=1,params=call)),file=engine_proc.stdin,flush=True)
            result=json.loads(engine_proc.stdout.readline())['result']
            if result.get('isError'):raise RuntimeError(result['content'][0]['text'])
            return result['content'][0]['text']
        try:
            time.sleep(.7)
            if preview:
                view=rpc('state',quickRead=True)
                buttons=live.visible_buttons(view)
                lane=live.Live(str(app.pid),view)
                lane.staged=True
                lane.begin()
                lane.accept(dict(verb='click',on=buttons['blue'],text=''))
                lane.accept(dict(verb='when',on=buttons['preview'],text='Selected: Blue, Large'))
                for _ in range(2):
                    call=lane.next()
                    assert call,(lane.halt,lane.view)
                    rpc('act',steps=call[1]['steps'])
                    lane.record(*call,True,rpc('state',quickRead=True))
                assert lane.next() is None
            else:
                route=live.LocalRoute.parse('Open Settings then Appearance then Advanced')
                start=time.perf_counter()
                for _ in range(4):
                    view=rpc('state',quickRead=True)
                    kind,value=route.advance(view)
                    print(kind,value,round((time.perf_counter()-start)*1000),'ms')
                    if kind!='click':break
                    rpc('act',steps=[dict(click=value)])
                assert kind=='done'
        finally:
            app.terminate()
            engine_proc.stdin.close()
        assert app.stdout.read().splitlines()==(['Blue','Preview'] if preview else ['Settings','Appearance','Advanced'])

if __name__=='__main__':
    with tempfile.TemporaryDirectory() as work:
        binary=Path(work)/'FlickRouteFixture'
        subprocess.run(['swiftc',ROOT/'test/FlickRouteFixture.swift','-o',binary],check=True)
        for engine in sys.argv[1:] or [Path.home()/'Applications/Flick.app/Contents/Resources/cu']:
            exercise(engine,binary)
            exercise(engine,binary,True)
