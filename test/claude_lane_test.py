"""The Claude adapter speaks the same messages as the app-server. No provider."""
import os, stat, sys, tempfile, time, unittest
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import claude_lane, foreground

FAKE='''#!/usr/bin/python3
import json,sys
for line in sys.stdin:
    d=json.loads(line)
    if d['type']=='control_request':
        print(json.dumps(dict(type='result',subtype='error_during_execution',is_error=True)),flush=True);continue
    text=d['message']['content'][0]['text']
    for part in ('{"do":','[]}'):print(json.dumps(dict(type='stream_event',event=dict(type='content_block_delta',delta=dict(type='text_delta',text=part)))),flush=True)
    if text!='hang':print(json.dumps(dict(type='result',subtype='success',is_error=False)),flush=True)
'''
class AdapterTests(unittest.TestCase):
    def setUp(self):
        self.dir=tempfile.TemporaryDirectory();tool=Path(self.dir.name)/'claude';tool.write_text(FAKE);tool.chmod(0o700)
        self.path=os.environ['PATH'];os.environ['PATH']=self.dir.name+os.pathsep+self.path
        self.out=[];self.lane=claude_lane.Lane('sonnet','low','rules',self.out.append)
        self.lane.send('thread/start',{},40);self.key=self.out.pop()['result']['thread']['id']
    def tearDown(self):
        self.lane.end();os.environ['PATH']=self.path;self.dir.cleanup()
    def until(self,method):
        stop=time.time()+5
        while time.time()<stop:
            for d in self.out:
                if d.get('method')==method:return d
            time.sleep(.01)
        self.fail('no '+method)
    def say(self,text):self.lane.send('turn/start',dict(threadId=self.key,input=[dict(type='text',text=text)]),41)
    def test_a_reply_arrives_as_one_turn(self):
        self.say('hi');done=self.until('turn/completed')['params']
        self.assertEqual(done['turn']['status'],'completed');self.assertEqual(self.out[0]['id'],41)
        self.assertEqual(self.until('item/completed')['params']['item']['text'],'{"do":[]}')
        self.assertEqual({d['params'].get('turnId',done['turn']['id']) for d in self.out[1:]},{done['turn']['id']})
    def test_interrupting_frees_the_thread_for_the_next_turn(self):
        self.say('hang');self.until('item/agentMessage/delta');self.lane.send('turn/interrupt',dict(threadId=self.key),42)
        self.assertEqual(self.until('turn/completed')['params']['turn']['status'],'interrupted')
        self.out.clear();self.say('next');self.assertEqual(self.until('turn/completed')['params']['turn']['status'],'completed')
    def test_only_its_own_threads_are_claimed(self):
        self.assertTrue(self.lane.owns('turn/start',dict(threadId=self.key),41));self.assertFalse(self.lane.owns('turn/start',dict(threadId='other'),3))
        self.assertFalse(self.lane.owns('thread/start',{},2))

class BillingTests(unittest.TestCase):
    def test_no_claude_call_can_use_fast_mode(self):
        root=Path(claude_lane.__file__).parent
        for name in ('agent.py','ink.py','bridge.py','claude_lane.py'):
            calls=[l for l in (root/name).read_text().splitlines() if "'claude','-p'" in l and not l.startswith('CLAUDE=')]
            self.assertEqual(calls,[],name)
        self.assertIn('{"fastMode":false}',claude_lane.CLAUDE);self.assertEqual(os.environ['CLAUDE_CODE_DISABLE_FAST_MODE'],'1')

class AuthorityTests(unittest.TestCase):
    SEEN={'e5':('Button','Publish'),'e6':('Button','Delete draft')}
    VIEW='e5 Button "Publish"\ne6 Button "Delete draft"'
    def ask(self,step,words,said=None):return foreground.consequence(dict(steps=[step]),self.SEEN,self.VIEW,words,said)
    def test_a_saved_meaning_never_gives_permission(self):
        self.assertIsNone(self.ask(dict(click='e5'),'publish the article','publish the article'))
        self.assertTrue(self.ask(dict(click='e5'),'publish the article','ship it'))
    def test_a_correction_replaces_earlier_permission(self):
        self.assertTrue(self.ask(dict(click='e5'),'publish it\nwait, leave that','wait, leave that'))
    def test_deleting_always_asks(self):self.assertTrue(self.ask(dict(click='e6'),'delete the draft','delete the draft'))

class AgreementTests(unittest.TestCase):
    def test_the_careful_route_cannot_delete_or_press_blind_spots(self):
        with tempfile.TemporaryDirectory() as d:
            Path(d,'f.confirm').write_text('tidy this up');seen=dict(e1=('Button','Delete card'),e2=('Button','Open'))
            held=lambda *steps:foreground.needs_agreement(dict(steps=list(steps)),seen,'',d+'/f')
            self.assertEqual(held(dict(click='e2'),dict(click='e1')),'Delete card');self.assertIsNone(held(dict(click='e2')))
            self.assertTrue(held(dict(click=[4,5])));self.assertEqual(held(dict(click='e9')),foreground.UNREAD)
if __name__=='__main__':unittest.main()
