import json
import pytest
import session,quick

@pytest.fixture
def host(monkeypatch):
    class Host:
        app='Practice'
        image=b'initial'
        hwnd=12
        steps=[]
        prompts=[]
        answers=[]
        reason=None
        def __init__(self,*args):pass
        def shortcut(self,words):return None
        def open(self):pass
        def close(self):pass
        def guard(self):pass
        def focus(self):return self.hwnd
        def read(self):
            if self.steps:self.image=b'updated'
            return '# window "Practice"\n'+('e1 StaticText "Groceries"' if self.steps else 'e1 Button "Open list"')
        def risk(self,step,task):return self.reason
        def act(self,step):self.steps.append(step)
        def turn(self,lane,prompt,image,effort,dispatch):
            self.prompts.append((prompt,image))
            text=json.dumps({'do':self.answers.pop(0)})
            for offset in range(0,len(text),7):
                lane.feed(text[offset:offset+7]);dispatch()
            lane.finish(text)
    monkeypatch.setattr(session,'Desktop',Host)
    monkeypatch.setattr(session,'Server',Host)
    return Host

def run(control=True,allow=False):
    return session.Session(lambda _:None,lambda text,reply:reply(allow)).run('default','Open the groceries list',control)

def test_preview_never_posts(host):
    host.answers=[[{'click':'e1'}]]
    with pytest.raises(PermissionError):run(False)
    assert not host.steps

def test_deny(host):
    host.reason='Send';host.answers=[[{'click':'e1'}]]
    assert run()=='Stopped.'
    assert not host.steps

def test_read_after_action(host):
    host.answers=[[{'click':'e1'},{'look':''}],[{'verb':'done','on':'Groceries','text':'Opened Groceries.'}]]
    assert 'Groceries' in run()
    assert host.steps==[{'click':'e1'}]
    assert host.prompts[-1][1]==b'updated'

def test_stop(host):
    s=session.Session(print,None);s.stop()
    assert s.run('default','Open the groceries list',True)=='Stopped.'
    assert not host.prompts

def test_scope():
    assert quick.shortcut('next tab','chrome.exe')=='ctrl+tab'
    assert not quick.shortcut('next tab then send','chrome.exe')
    assert not quick.shortcut('next tab','cmd.exe')

def test_background_only(host,monkeypatch):
    monkeypatch.setattr(session.background,'capture',lambda _:b'window')
    host.answers=[[{'say':'Bread'}]]
    assert session.Session(print,None).run('default','What item?',True,(1,2,'List'))=='Bread'
    assert host.prompts[0][1]==b'window' and not host.steps
