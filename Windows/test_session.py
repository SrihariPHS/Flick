import asyncio
from types import SimpleNamespace
import pytest
from PIL import Image
from freefall import providers
from freefall.act import backend,interrupt,focus
from freefall.act.quartz import DryRunBackend
from freefall.capture import backends,displays
from freefall.providers.fake import FakeProvider
from freefall.types import DisplayGeometry
from session import Session,configure


@pytest.mark.parametrize('live',[False,True])
def test_run(monkeypatch,live):
    seen=[]; progress=[]; injected=[]; fake=FakeProvider()
    class Desktop(DryRunBackend):
        def post(self,e):
            if live:injected.append(e)
            super().post(e)
    async def stream(*args,images,**kwargs):
        seen.append(images[-1].seq)
        yield 'click 10 10\nanswer "Result 391"\ndone "Finished"\n'
    fake.stream=stream
    monkeypatch.setattr(providers,'get_provider',lambda *_:fake)
    monkeypatch.setattr(displays,'pick_display',lambda _:DisplayGeometry(1,0,0,100,100))
    monkeypatch.setattr(displays,'cursor_position',lambda:(0,0))
    monkeypatch.setattr(backends,'make_backend',lambda *_:SimpleNamespace(name='fake',grab=lambda *_:Image.new('RGB',(100,100))))
    monkeypatch.setattr(interrupt.UserInputMonitor,'start',lambda self:self)
    monkeypatch.setattr(focus,'make_front_app',lambda:None)
    modes=[]
    monkeypatch.setattr(backend,'make_input_backend',lambda enabled:modes.append(enabled) or Desktop())
    s=Session(progress.append,lambda text,cb:cb(False))
    result=s.run('ollama','example','','click the button',live)
    assert seen and modes==[live] and bool(injected)==live
    assert '391' in result and progress
    assert result.startswith('Preview only')!=live


def test_cancel_and_gate(monkeypatch):
    from freefall.safety import KillSwitch
    import freefall.safety.gate as gate
    monkeypatch.setattr(gate,'describe_command',lambda cmd:'Send')
    s=Session(print,lambda prompt,respond:respond(False))
    assert not asyncio.run(s.confirm(None,SimpleNamespace(reason='Review')))
    s.stop();k=KillSwitch();s.bind(k)
    assert k.stopped
    with pytest.raises(ValueError):configure('ollama','foo:cloud','','.',True)
    with pytest.raises(ValueError):configure('openai','model','','.',True)
    cfg=configure('ollama','model','','.',True)
    assert cfg.confirmations and cfg.risk_check=='mutating' and cfg.decider=='local'

def test_background_window_only(monkeypatch):
    import background
    target=(301,492,'Test document')
    frames=[]
    async def stream(messages,images):
        frames.extend(images)
        yield 'Two tabs.'
    monkeypatch.setattr(background,'get_provider',lambda *args:SimpleNamespace(stream=stream))
    monkeypatch.setattr(background,'capture',lambda selected:('only',selected))
    session=Session(lambda _:None,lambda *_:pytest.fail('approval'))
    asyncio.run(background.read_window(session,SimpleNamespace(provider='fake'),target,'Count tabs'))
    assert frames==[('only',target)] and session.reply=='Two tabs.'
    monkeypatch.setattr(background,'scroll',lambda selected,direction:(selected,direction))
    asyncio.run(background.read_window(session,None,target,'Scroll down'))
    assert session.reply==(target,'down')
    session.stop()
    asyncio.run(background.read_window(session,None,target,'Scroll up'))
    assert session.reply==(target,'down')


def test_window_identity(monkeypatch):
    import background
    monkeypatch.setattr(background,'windows',lambda:[('Doc',(22,33,'Doc'))])
    background.check((22,33,'Doc'))
    for identity in ((22,34,'Doc'),(12,33,'Doc'),(22,33,'Mail')):
        with pytest.raises(RuntimeError):background.check(identity)


def test_local_download(monkeypatch):
    import session, threading
    from io import BytesIO
    def connect(req, timeout):
        assert req.full_url=='http://127.0.0.1:11434/api/pull'
        assert session.json.loads(req.data)['model']=='gemma3:4b'
        return BytesIO(b'{"total":10,"completed":5}\n{"status":"success"}\n')
    monkeypatch.setattr(session.urllib.request,'build_opener',lambda *args:SimpleNamespace(open=connect))
    progress=[]
    stop=threading.Event()
    assert session.download_model(progress.append,stop)
    assert '50%' in progress[0]
    stop.set()
    assert not session.download_model(progress.append,stop)
    for body in (b'',b'{"error":"Disk full"}\n'):
        monkeypatch.setattr(session.urllib.request,'build_opener',lambda *args:SimpleNamespace(open=lambda *a,**k:BytesIO(body)))
        with pytest.raises(RuntimeError):session.download_model(progress.append,threading.Event())
