"""Flick's own tools through the real bridge: the question it asks, what a no does, and talking while one runs.

A scripted model and a made-up home. Nothing real is touched. python3 test/uses_test.py
"""
import json, os, select, shutil, signal, subprocess, sys, tempfile, time, unittest
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1];sys.path[:0]=[str(ROOT),str(ROOT/'test')]
from lane_test import PROVIDER
from coach_test import CONTROLS

LISTENS=PROVIDER.replace("with open('turns','a')","open('told','a').write(line)\n        with open('turns','a')",1)
SLOW='''
from kit import tool,CHANGE,Done
import time
@tool('test.slow','slow work',effect=CHANGE,says='Doing the slow thing')
def slow(job):
    for i in range(400):job.check();time.sleep(.02)
    return Done('Finished the slow thing.')
'''
class Uses(unittest.TestCase):
    def run_(self,lane,words='tidy my downloads',allow=True,files=3,during=None,extra='',details=None,**ask):
        with tempfile.TemporaryDirectory() as tmp:
            work=Path(os.path.realpath(tmp));home=work/'home';seen=[];(home/'Downloads').mkdir(parents=True)
            for i in range(files):(home/f'Downloads/{i}.pdf').write_text(str(i))
            for f in ROOT.glob('*.py'):shutil.copy(f,work/f.name)
            if extra:(work/'coach.py').write_text((work/'coach.py').read_text()+extra) # any module the registry loads
            if details:(home/'.data').mkdir();(home/'.data/details').write_text(json.dumps(details))
            (work/'view').write_text('# window "Sheet"\ne1 Button "Insert"\ne3 TextField "Phone" = ""\ne4 TextField "Mobile" = ""');(work/'acts').write_text('')
            for name,body in {'cu':CONTROLS,'Foreground':'print("1/2")','codex':LISTENS}.items():p=work/name;p.write_text('#!'+sys.executable+'\n'+body);p.chmod(0o700)
            (work/'script').write_text(json.dumps(dict(lane=lane,verdict=dict(verdict='uncertain',evidence='',remaining='x',method=''),full={})))
            env=dict(PATH=tmp,TMPDIR=tmp,HOME=str(home),FLICK_HOME_FOLDER=str(home),FLICK_DATA=str(home/'.data'),FLICK_NO_INDEX='1',FLICK_PLAIN='1')
            with subprocess.Popen([sys.executable,'bridge.py'],cwd=work,env=env,start_new_session=True,stdin=-1,stdout=-1,bufsize=0) as p:
                send=lambda **d:p.stdin.write((json.dumps(d)+'\n').encode())
                try:
                    while True:
                        self.assertTrue(select.select([p.stdout],[],[],15)[0],seen[-4:]);e=json.loads(p.stdout.readline());seen.append(e)
                        if e.get('ready'):send(utterance=words,text=words,focus='Sheet',direct=True,voice=False,notes='',history='',**ask)
                        if 'accessID' in e:send(accessID=e['accessID'],allow=allow)
                        if 'host' in e:send(hosted=e['host']['id'],result=dict(ok=True,said=''))
                        if during and e.get('status')==during[0]:send(**during[1]);during=None
                        if 'done' in e or 'error' in e:break
                    self.files={str(f.relative_to(home)) for f in home.rglob('*.pdf')};self.acts=(work/'acts').read_text();left=lambda n:(work/n).read_text() if (work/n).exists() else '';self.turns=len(left('turns').splitlines());self.told=left('told');return e,seen
                finally:
                    if p.poll() is None:os.killpg(p.pid,signal.SIGTERM)
                    p.wait(timeout=4)
    SORT=dict(do=[('use','files.sort','{"folder":"Downloads"}'),('done','','Everything is perfect now.')])
    def test_done_in_one_turn_with_what_really_happened(self):
        end,seen=self.run_([self.SORT]);self.assertEqual((end['outcome'],self.turns),('verified',1));self.assertIn('Sorted 3 files',end['done']);self.assertNotIn('perfect',end['done'])
        self.assertIn('Downloads/Documents/0.pdf',self.files);self.assertTrue(any(e.get('undoable') for e in seen));self.assertFalse(any('accessID' in e for e in seen))
    def test_a_big_change_is_shown_and_no_stops_it(self):
        end,seen=self.run_([self.SORT],files=30,allow=False);card=next(e for e in seen if 'accessID' in e)
        self.assertTrue(card['accessLines']);self.assertTrue(card['once'] and card['confirm']);self.assertEqual(end['outcome'],'stopped');self.assertIn('Nothing was changed',end['done']);self.assertIn('Downloads/0.pdf',self.files)
    def test_a_big_change_goes_ahead_after_yes(self):end,_=self.run_([self.SORT],files=30);self.assertEqual(end['outcome'],'verified');self.assertIn('Downloads/Documents/29.pdf',self.files)
    def test_looking_only(self):end,_=self.run_([self.SORT,dict(do=[('say','','I can only look right now.')]),dict(do=[('say','','I can only look right now.')])],review=True);self.assertIn('Downloads/0.pdf',self.files)
    def test_an_answer_written_early_is_not_believed(self):
        end,_=self.run_([dict(do=[('use','files.look','Downloads'),('say','','There are 99 files.')]),dict(do=[('say','','There are 3 files.')])],words='how many files are in my downloads');self.assertEqual(end['done'],'There are 3 files.')
    def test_a_failed_tool_never_counts_as_done(self):
        end,seen=self.run_([dict(do=[('use','files.sort','{"folder":"Nowhere"}'),('done','','Sorted it.')]),dict(do=[('ask','','Which folder do you mean?')]),dict(do=[('ask','','Which folder do you mean?')])]);self.assertNotIn(end['outcome'],('verified','observed'));self.assertNotIn('Sorted it',end['done'])
    def test_new_words_stop_the_work_and_are_followed(self):
        change=dict(steer=True,text='stop, just count them',utterance='stop, just count them',focus='Sheet');began=time.time()
        end,seen=self.run_([dict(do=[('use','test.slow','{}'),('done','','Did it.')]),dict(do=[('use','files.look','Downloads'),('look','','')]),dict(do=[('say','','There are 3 files.')])],extra=SLOW,during=('Doing the slow thing',change))
        self.assertEqual(end['done'],'There are 3 files.');self.assertLess(time.time()-began,7);self.assertFalse(any('Finished the slow' in str(e) for e in seen))
    def test_a_fault_is_checked_and_their_own_facts_are_looked_up(self):
        # The same shape of question. One is about something broken, the other about their papers.
        checks="\nimport mend\nmend.examine=lambda *a,**k:[]\n" if sys.platform=='darwin' else ''
        for words,papers in (('what is wrong with my printer',False),('when does my lease end',True)):
            with self.subTest(words):self.run_([dict(do=[('say','','I had a look.')])]*3,words=words,extra=checks);self.assertEqual('Look with files.find first' in self.told,papers)

    FILL=dict(do=[('set','e3','{me.phone}'),('set','e4','{me.phone}'),('done','','Filled it in.')])
    def test_a_yes_for_phone_does_not_approve_email(self):
        first=dict(do=[('set','e3','{me.phone}'),('look','','')])
        second=dict(do=[('set','e4','{me.email}'),('done','','Filled it in.')])
        _,seen=self.run_([first]+[second]*4,words='complete this page',details={'phone':'0412345678','email':'a@example.com'})
        self.assertEqual(sum(bool(e.get('confirm')) for e in seen),2)
    def test_asking_for_it_is_the_yes(self):
        end,seen=self.run_([self.FILL]*4,words='put my number in',details={'phone':'0412345678'})
        self.assertFalse([e for e in seen if e.get('confirm')]);self.assertIn('0412345678',self.acts);self.assertNotIn('0412345678',self.told)
    def test_a_missing_detail_is_typed_into_the_card(self):
        ask=dict(do=[('use','me.ask','{"names":["phone","password"]}'),('look','','')]);end,seen=self.run_([ask,dict(do=[('say','','Please fill in the password yourself.')])]+[dict(do=[('say','','Please fill in the password yourself.')])]*3,words='complete this page')
        self.assertFalse([e for e in seen if 'host' in e]);self.assertIn('never asks for password',self.told)
        ask=dict(do=[('use','me.ask','{"names":["phone"]}'),('look','','')]);end,seen=self.run_([ask]+[dict(do=[('say','','I left it empty.')])]*3,words='complete this page')
        self.assertEqual([e['host']['names'] for e in seen if 'host' in e],[['phone']]);self.assertIn('chose not to give phone',self.told)
    def test_saved_details_go_into_an_app_only_after_a_yes(self):
        end,seen=self.run_([self.FILL],words='complete this page',allow=False,details={'phone':'0412345678'});cards=[e for e in seen if e.get('confirm')]
        self.assertEqual([c['accessMessage'] for c in cards],['Fill in your saved details in Sheet?']);self.assertEqual((self.acts,end['outcome']),('','blocked'))
        end,seen=self.run_([self.FILL]*4,words='complete this page',details={'phone':'0412345678'})
        self.assertEqual(sum(bool(e.get('confirm')) for e in seen),1);self.assertIn('0412345678',self.acts);self.assertNotIn('{me.',self.acts);self.assertFalse(any('0412345678' in json.dumps(e) for e in seen))

if __name__=='__main__':unittest.main()
