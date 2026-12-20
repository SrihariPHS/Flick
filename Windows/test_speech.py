import asyncio
import speech
from quick import shortcut

def test_shortcut_scope():
    assert shortcut('next tab','chrome.exe')==('control','tab')
    for words in ('send it','press enter','close tab','next tab then send it','delete this'):
        assert shortcut(words,'chrome.exe') is None
    assert shortcut('next tab','other.exe') is None

def test_reconnect(monkeypatch):
    statuses=[]
    call=speech.Call(statuses.append,None)
    async def listen():
        if len(statuses)<2:raise OSError()
    monkeypatch.setattr(call,'prepare',lambda:None)
    monkeypatch.setattr(call,'listen',listen)
    monkeypatch.setattr(call.end,'wait',lambda _:False)
    call.run()
    assert len(statuses)==2

def test_muting_during_transcription(monkeypatch):
    from types import SimpleNamespace
    results=[]
    call=speech.Call(lambda _:None,lambda *args:results.append(args))
    class Decoder:
        async def transcribe(self,*args):
            call.pause(True)
            call.pause(False)
            return 'do this'
    async def stream():
        try:yield bytes(640),16000
        finally:call.stop()
    monkeypatch.setattr(speech,'heard_speech',lambda *_:True)
    monkeypatch.setattr(speech.EnergyVAD,'feed',lambda *a,**kw:[SimpleNamespace(kind='end',pcm=b'x')])
    asyncio.run(call.listen(stream,Decoder()))
    assert call.epoch>=3 and not results
