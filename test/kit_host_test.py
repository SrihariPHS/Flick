"""The host beside the agent: what it answers, what it asks for, and that it ends with the one who started it.

Real process, a made-up home. python3 test/kit_host_test.py
"""
import json, os, subprocess, sys, tempfile, time, unittest
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
APP='# window "Sheet"\ne1 Button "Insert"\ne2 Button "Format"'
MENU=APP+'\ne7 MenuItem "Bar chart"'
class Host(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory();self.home=Path(os.path.realpath(self.tmp.name));(self.home/'Downloads').mkdir()
        env=dict(PATH='/usr/bin:/bin',HOME=str(self.home),FLICK_HOME_FOLDER=str(self.home),FLICK_DATA=str(self.home/'data'),FLICK_NO_INDEX='1',FLICK_PLAIN='1',TMPDIR=self.tmp.name)
        self.p=subprocess.Popen([sys.executable,str(ROOT/'kit_host.py')],env=env,stdin=-1,stdout=-1,stderr=subprocess.DEVNULL,text=True,bufsize=1)
    def tearDown(self):
        self.p.stdin.close();self.p.wait(6);self.p.stdout.close();self.tmp.cleanup()
    def send(self,**d):self.p.stdin.write(json.dumps(d)+'\n')
    def next(self):return json.loads(self.p.stdout.readline())
    def end(self,**replies):
        """Goes on to the last line, answering on the way."""
        seen=[]
        while True:
            d=self.next();seen.append(d)
            if 'text' in d:self.seen=seen;return d
            if 'ask' in d:self.send(id=d['id'],agree=replies.get('agree',True))
            if 'app' in d:self.send(id=d['id'],hosted=d['key'],result=replies.get('app',dict(ok=True,said='')))
    def fill(self,n=30):
        for i in range(n):(self.home/f'Downloads/{i}.pdf').write_text(str(i))
    def moved(self):return len(list((self.home/'Downloads').rglob('*/*.pdf')))
    def test_a_big_change_asks_and_can_be_taken_back(self):
        self.fill();self.send(id=1,do='use',name='files.sort',args=dict(folder='Downloads'),words='tidy my downloads');d=self.end(agree=False)
        ask=next(x for x in self.seen if 'ask' in x);self.assertTrue(ask['lines']);self.assertFalse(d['ok']);self.assertIn('said no',d['text']);self.assertEqual(self.moved(),0)
        self.send(id=2,do='use',name='files.sort',args=dict(folder='Downloads'),words='tidy my downloads');d=self.end()
        self.assertTrue(d['ok'] and d['undoable'] and d['undo'] and d['changed']);self.assertEqual(self.moved(),30)
        self.send(id=3,do='use',name='undo',args={},words='undo that');d=self.end();self.assertTrue(d['ok'],d);self.assertEqual(self.moved(),0)
    def test_looking_only_changes_nothing(self):
        self.fill(3);self.send(id=1,do='use',name='files.sort',args=dict(folder='Downloads'),look=True);d=self.end();self.assertFalse(d['ok']);self.assertEqual(self.moved(),0)
    def test_a_reminder_goes_to_the_app(self):
        at=time.strftime('%Y-%m-%d %H:%M',time.localtime(time.time()+7200));self.send(id=1,do='use',name='later.add',args=dict(say='stretch',at=at),words='remind me to stretch');d=self.end()
        q=next(x['app'] for x in self.seen if 'app' in x);self.assertEqual((q['do'],q['op'],q['say']),('later','add','stretch'));self.assertIn('I’ll remind you',d['done'])
        self.send(id=2,do='use',name='later.add',args=dict(say='stretch',at=at),words='x',private=True);d=self.end();self.assertFalse(d['ok']);self.assertFalse(any('app' in x for x in self.seen))
    def test_details_never_reach_a_model(self):
        self.send(id=1,do='told',words="save my phone number, it's 0412 345 678");d=self.end();self.assertEqual((d['ok'],d['detail']),(True,'phone'))
        line=(self.home/'data/standing.txt').read_text();self.assertIn('{me.phone}',line);self.assertNotIn('0412',line)
        self.send(id=2,do='fill',args=dict(steps=[dict(set='e3',value='{me.phone}')]),app='Safari',words='fill this in',request='a');d=self.end()
        self.assertEqual(d['args']['steps'][0]['value'],'0412 345 678');self.assertEqual(next(x for x in self.seen if 'ask' in x)['lines'],['Phone'])
        self.send(id=3,do='fill',args=dict(steps=[dict(set='e3',value='{me.phone}')]),app='Mail',words='fill this in',request='b');d=self.end(agree=False);self.assertNotIn('args',d)
        self.send(id=4,do='fill',args=dict(steps=[dict(set='e3',value='{me.passport}')]),app='Mail',request='b');d=self.end();self.assertFalse(d['ok']);self.assertFalse(any('ask' in x for x in self.seen))
        self.send(id=5,do='clean',item=[dict(type='text',text='e3 TextField "Phone" = "0412 345 678"')]);self.assertEqual(self.end()['item'][0]['text'],'e3 TextField "Phone" = "{me.phone}"')
    def test_guided_step_by_step(self):
        view=APP;self.send(id=1,do='guide',app='Sheet',steps=[dict(on='e1',text='Click Insert: charts live here'),dict(on='Bar chart',text='Click Bar chart')]);shown=[]
        while True:
            d=self.next()
            if 'need' in d:
                n=d['need'];self.send(id=1,key=d['key'],got=view if n['what']=='read' else '10 20 30 40')
            elif 'show' in d:shown.append(d['show']);view=MENU;self.send(id=1,touch=dict(inside=True))
            elif 'text' in d:break
        self.assertEqual([(s['step'],s['text'],s['kind']) for s in shown],[(1,'Click Insert: charts live here','click'),(2,'Click Bar chart','menu')]);self.assertEqual(d['walked'],2);self.assertIn('every step',d['text'])
    def test_words_end_the_guide(self):
        self.send(id=1,do='guide',app='Sheet',steps=[dict(on='e2',text='Click Format')])
        while True:
            d=self.next()
            if 'need' in d:self.send(id=1,key=d['key'],got=APP if d['need']['what']=='read' else '10 20 30 40')
            elif 'show' in d:self.send(id=1,stop=True)
            elif 'text' in d:break
        self.assertIn('Click Format',d['text']);self.assertTrue(d['broke'])
    def test_two_at_once_and_an_unknown_one(self):
        # Hold the first request at the app until the second finishes. A disk scan can finish before the second even starts.
        self.send(id=1,do='use',name='later.list',args={})
        pending=self.next()
        while 'tell' in pending:pending=self.next()
        self.assertEqual((pending['id'],pending['app']['op']),(1,'list'))
        self.send(id=2,do='use',name='no.such',args={});d=self.end()
        self.assertEqual(d['id'],2);self.assertFalse(d['ok']);self.assertIn('no tool called',d['text'])
        self.send(id=1,hosted=pending['key'],result=dict(ok=True,said='Stretch at noon'))
        d=self.end();self.assertEqual((d['id'],d['ok'],d['text']),(1,True,'Stretch at noon'))
        self.send(id=3,do='use',name='files.space',args={});d=self.end()
        self.assertEqual(d['id'],3);self.assertTrue(d['ok'],d)
    def test_the_list_is_short_and_has_what_matters(self):
        said=subprocess.run([sys.executable,str(ROOT/'kit_host.py'),'menu'],capture_output=True,text=True,env=dict(PATH='/usr/bin:/bin',HOME=str(self.home),FLICK_DATA=str(self.home/'data'))).stdout
        for name in ('later.add','web.weather','mend.check','me.ask','undo','make.app','mac.set','papers.fill','files.sort'):self.assertIn(name,said)
        self.assertNotIn('files.move',said);self.assertLess(len(said),7500)
if __name__=='__main__':unittest.main()
