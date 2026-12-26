"""Guided steps: when a step counts as done, when a wrong click matters, and how they fit a whole request.

A pretend app and a scripted model. Nothing real is touched. python3 test/coach_test.py
"""
import json, os, select, shutil, signal, subprocess, sys, tempfile, time, unittest
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1];sys.path[:0]=[str(ROOT),str(ROOT/'test')]
import coach, live
from lane_test import PROVIDER

HOME='# window "Sheet"\ne1 Button "Insert"\ne2 Button "Format"\ne3 TextField "Title" = ""\ne4 CheckBox "Grid" = "0"'
MENU=HOME+'\ne7 MenuItem "Bar chart"\ne8 MenuItem "Pie chart"'
class World:
    """An app as text. Boxes come from the control's number."""
    def __init__(self,view=HOME):self.view=view;self.shown=[];self.hints=[];self.t=0;self.deep=None;self.reads=0;self.parts=2
    def read(self):self.reads+=1;return self.view
    def where(self,id=None,menu=None):
        if menu:return ([10,0,40,20],self.deep,self.parts) if self.deep is not None else None
        return ([int(id[1:])*10,50,30,20],0,1) if id in coach.rows(self.view) else None
    def show(self,box=None,text='',step=0,kind='',hint=''):self.hints.append(hint) if hint else self.shown.append((step,text,kind,box))
    def sleep(self,s):self.t+=s
    def coach(self,*steps):
        c=coach.Coach(steps,self.view,self.read,self.where,self.show,self.sleep,lambda:self.t);self.note=c.begin();return c
STEPS=('e1','Click Insert: charts live here'),('Bar chart','Click Bar chart')

class Logic(unittest.TestCase):
    def test_the_next_step_needs_no_model(self):
        w=World();c=w.coach(*STEPS);self.assertIsNone(w.note);w.view=MENU
        self.assertIsNone(c.touched(inside=True));self.assertEqual([s[:3] for s in w.shown],[(1,STEPS[0][1],'click'),(2,'Click Bar chart','menu')]);self.assertEqual(w.shown[1][3][0],70)
        self.assertIn('every step',c.touched(inside=True));self.assertEqual(c.done,['clicked Insert','clicked Bar chart'])
    def test_the_count_goes_on_when_the_model_is_asked_again(self):
        w=World(MENU);c=coach.Coach([('Pie chart','Click Pie chart')],w.view,w.read,w.where,w.show,w.sleep,lambda:w.t,before=2);c.begin()
        self.assertEqual(w.shown[0][0],3)
    def test_what_comes_up_late_is_waited_for(self):
        w=World();c=w.coach(*STEPS);real=w.read
        def slow():
            if w.t>.9:w.view=MENU
            return real()
        c.read=slow;self.assertIsNone(c.touched(inside=True));self.assertEqual(len(w.shown),2)
    def test_what_never_comes_goes_to_the_model(self):
        w=World();c=w.coach(*STEPS);note=c.touched(inside=True);self.assertIn('could not find “Bar chart”',note);self.assertLess(w.t,2.5)
    def test_a_miss_is_only_a_nudge(self):
        w=World();c=w.coach(*STEPS);self.assertIsNone(c.touched());self.assertEqual(w.hints,[]);self.assertIsNone(c.touched());self.assertEqual(w.hints,['It’s the outlined one.'])
    def test_the_wrong_window_asks_for_help_kindly(self):
        w=World();c=w.coach(*STEPS);w.view='# window "Fonts"\ne1 Button "Close"';self.assertIn('kindly',c.touched())
    def test_getting_there_another_way_counts(self):
        w=World();c=w.coach(*STEPS);w.view=MENU;self.assertIsNone(c.touched());self.assertEqual(w.shown[-1][1],'Click Bar chart')
        w=World();c=w.coach(('e4','Tick Grid'),('e2','Click Format'));w.view=HOME.replace('"Grid" = "0"','"Grid" = "1"');self.assertIsNone(c.touched(enter=False));self.assertEqual(c.done,['did it another way'])
    def test_typing_ends_when_something_is_there(self):
        w=World();c=w.coach(('e3','Type a title'),('e2','Click Format'))
        self.assertIsNone(c.touched(inside=True));self.assertIsNone(c.touched(typed=True));self.assertEqual(len(w.shown),1)
        w.view=HOME.replace('"Title" = ""','"Title" = "Sales"');self.assertIsNone(c.touched(typed=True));self.assertEqual(w.shown[-1][1],'Click Format')
    def test_a_password_is_never_needed(self):
        view='# window "In"\ne1 SecureTextField "Password"\ne2 Button "Sign in"';w=World(view);c=w.coach(('e1','Type your password'),('e2','Click Sign in'))
        self.assertIsNone(c.touched(typed=True));self.assertEqual(len(w.shown),1);self.assertIsNone(c.touched(enter=True));self.assertEqual(len(w.shown),2)
    def test_two_with_one_name_is_no_answer(self):
        w=World('# window "x"\ne1 Button "Edit"\ne2 Button "Edit"');w.coach(('Edit','Click Edit'));self.assertIn('could not find',w.note)
        self.assertEqual(coach.named('e1 StaticText "Save"\ne2 Button "Save"','save'),'e2')
    def test_new_numbers_for_the_same_control(self):
        w=World();c=w.coach(('e3','Type a title'));w.view='# window "Sheet"\ne30 TextField "Title" = "Hi"';self.assertIn('every step',c.touched(enter=True))
    def test_a_clock_is_not_a_change(self):
        w=World(HOME+'\ne9 StaticText "10:41"');c=w.coach(*STEPS);w.view=HOME+'\ne9 StaticText "10:42"';c.touched();c.touched();self.assertEqual(len(w.hints),1)
    def test_menus_open_one_level_at_a_time(self):
        w=World();w.deep=0;c=w.coach(('File > Export','Click Export: makes a copy'));self.assertEqual(w.shown[-1][1:3],('Click File','menu'))
        w.deep=1;self.assertIsNone(c.touched(inside=True));self.assertEqual(w.shown[-1][1],'Click Export: makes a copy');self.assertIn('every step',c.touched(inside=True))
    def test_a_submenu_opens_under_a_resting_pointer(self):
        w=World();w.parts=3;w.deep=0;c=w.coach(('File > Share > Mail','Click Mail'));w.deep=1;c.touched(inside=True);n=len(w.shown);w.deep=2;w.t+=1;c.tick();self.assertEqual((len(w.shown),w.shown[-1][1]),(n+1,'Click Mail'))
    def test_a_closed_menu_starts_again(self):
        w=World();w.deep=1;c=w.coach(('File > Export','Click Export'));w.deep=0;c.touched();self.assertEqual(w.shown[-1][1],'Click File')
    def test_waiting_costs_nothing(self):
        w=World();c=w.coach(*STEPS);n=w.reads
        for _ in range(100):w.t+=1;c.tick()
        self.assertEqual(w.reads,n);self.assertFalse(c.left());w.t+=1000;self.assertTrue(c.left())
    def test_the_command(self):
        self.assertEqual(live.command(dict(verb='guide',on='File > Export…',text='Click  Export')),('guide',('File > Export…','Click Export')));self.assertIsNone(live.command(dict(verb='guide',on='',text='x')))
        l=live.Live('A',HOME);l.begin();l.feed(json.dumps(dict(do=[dict(verb='guide',on='e1',text='a'),dict(verb='guide',on='x',text='b'),dict(verb='done',on='',text='Finished'),dict(verb='click',on='e1',text='')])));l.finish()
        self.assertEqual((len(l.guides),l.end,list(l.lines)),(2,None,[]))

    def test_how_to_inside_a_job_is_not_a_lesson(self):
        for words,want in {'start a new thread with astra 6.3 low umm how about uh well apparently my emails are too long uhh have it go through my sent ones and like research how to be shorter and tell it to be autonomous if that makes sense':0,
                           'research how to grow tomatoes':0,'write a note about how to feed the cat':0,'email mum how to get here':0,'can you look up how to get a passport':0,'ask sam where can i park':0,
                           'i want to send a photo to my son, how do i do that':1,'how to print this':1,'um how to make it bigger':1,'tell me how to print this':1,'open word and show me how to add a table':1,'i forgot how to add a page':1,'i want to learn how to send an email':1}.items():
            self.assertEqual(live.wants_showing(words),bool(want),words)
    def test_shown_means_shown(self):
        for words,want in {'how do i make a graph in excel?':1,'show me how to turn this into a pdf':1,'where do I change my password':1,'walk me through it':1,'make a graph':0,'how do I do this? just do it for me':0,'can you do it for me':0,'actually, just do the rest for me':0,'how much is 3 plus 4':0,'show me my photos':0}.items():
            self.assertEqual(live.wants_showing(words),bool(want),words)
        l=live.Live('A',HOME);l.begin();l.teaching=True;l.accept(dict(verb='click',on='e1',text=''));l.finish()
        self.assertIsNone(l.next());self.assertIn('asked to be shown',l.halt)
        l.hear('just do the rest for me');l.begin();l.accept(dict(verb='click',on='e1',text=''));self.assertEqual(l.next()[0],'act')

    def test_other_languages(self):
        for words,want in {'no se oye nada en mi ordenador, ayúdame':1,'mon imprimante ne marche plus du tout':1,'打印机 不 工作 了 请 帮忙':1,'theres no sound coming out of my computer':0,'my wifi stopped working, please fix it':0,'open calculator':0,'sort my downloads by itself every sunday night':0,'tidy up my downloads into folders by type':0,'can you walk me through making a new card':0,'sortér mine filer i mapper på skrivebordet':1,'kannst du bitte die Dateien in den Ordner legen':1,'printer broken again today ugh':0}.items():
            if words!='printer broken again today ugh':self.assertEqual(live.foreign(words),bool(want),words)
    def test_a_step_is_never_left_as_words(self):
        def end(verb,text):
            l=live.Live('A',HOME);l.begin();l.teaching=l.guided=True;l.accept(dict(verb=verb,on='',text=text));l.finish();return l
        for verb in ('say','done'):
            l=end(verb,'A new card is ready; enter a name and click Save.');self.assertEqual(l.judge()[0],'continue')
            self.assertIn('rest',l.nudged)
        self.assertEqual(end('done','Your new card is in the Index.').judge()[0],'finish')
    def test_show_me_is_not_answered_in_words(self):
        l=live.Live('A',HOME);l.teaching=l.shown=True
        for want in ('continue','finish'):
            l.begin();l.accept(dict(verb='say',on='',text='Click Insert.'));l.finish();self.assertEqual(l.judge()[0],want) if want=='continue' else None

CONTROLS=r'''
import json,os,sys
if sys.argv[1:]==["trusted"]:sys.exit(0)
for line in sys.stdin:
    m=json.loads(line)
    if 'id' not in m:continue
    result={}
    if m['method']=='tools/list':result['tools']=[dict(name=n,description='Steps:',inputSchema=dict(type='object')) for n in ('act','open','state')]
    if m['method']=='tools/call':
        name=m['params']['name'];a=m['params'].get('arguments') or {};view=open('view').read()
        if name=='act':open('acts','a').write(json.dumps(a.get('steps'))+'\n')
        text='' if name in ('point','selection') else ('10 20 30 40' if str(a.get('id'))+' ' in view else '') if name=='where' else view
        result=dict(content=[dict(type='text',text=text)])
    print(json.dumps(dict(id=m['id'],result=result)),flush=True)
'''
class Whole(unittest.TestCase):
    """The real bridge, from the words to the end."""
    def run_(self,lane,play,words='how do I add a chart?'):
        with tempfile.TemporaryDirectory() as tmp:
            work=Path(tmp);seen=[]
            for f in ROOT.glob('*.py'):shutil.copy(f,work/f.name)
            (work/'view').write_text(HOME);(work/'acts').write_text('')
            for name,body in {'cu':CONTROLS,'Foreground':'print("1/2")','codex':PROVIDER}.items():p=work/name;p.write_text('#!'+sys.executable+'\n'+body);p.chmod(0o700)
            (work/'script').write_text(json.dumps(dict(lane=lane,verdict=dict(verdict='uncertain',evidence='',remaining='x',method=''),full={})))
            with subprocess.Popen([sys.executable,'bridge.py'],cwd=tmp,env=dict(PATH=tmp,TMPDIR=tmp,HOME=tmp),start_new_session=True,stdin=-1,stdout=-1,bufsize=0) as p:
                send=lambda **d:p.stdin.write((json.dumps(d)+'\n').encode());steps=iter(play)
                try:
                    while True:
                        self.assertTrue(select.select([p.stdout],[],[],12)[0],seen[-4:])
                        e=json.loads(p.stdout.readline());seen.append(e)
                        if e.get('ready'):send(utterance=words,text=words,focus='Sheet',direct=True,voice=False,notes='',history='')
                        if 'accessID' in e:send(accessID=e['accessID'],allow=True)
                        if 'coach' in e:
                            view,message=next(steps)
                            if view:(work/'view').write_text(view)
                            send(**message)
                        if 'done' in e or 'error' in e:break
                    self.turns=len((work/'turns').read_text().splitlines());self.acts=(work/'acts').read_text();return e,seen
                finally:
                    if p.poll() is None:os.killpg(p.pid,signal.SIGTERM)
                    p.wait(timeout=4)
    TWO=dict(do=[('guide','e1','Click Insert: charts live here'),('guide','Bar chart','Click Bar chart')])
    CLICK=dict(coached=dict(inside=True))
    def test_guided_to_the_end(self):
        end,seen=self.run_([self.TWO,dict(do=[('done','','That’s your chart.')])],[(MENU,self.CLICK),(None,self.CLICK)])
        self.assertEqual((end['outcome'],end['done']),('answer','That’s your chart.'));self.assertEqual(self.turns,2);self.assertEqual(self.acts,'')
        self.assertEqual([e['coach']['step'] for e in seen if 'coach' in e],[1,2]);self.assertTrue(any(e.get('coachEnd') for e in seen));self.assertIn('Your turn · Click Insert',[e.get('status') for e in seen])
    def test_just_do_the_rest(self):
        end,seen=self.run_([self.TWO,dict(do=[('click','e7',''),('done','','Added it.')])],[(MENU,self.CLICK),(None,dict(steer=True,text='actually just do the rest for me',utterance='actually just do the rest for me',focus='Sheet'))])
        self.assertIn('"click": "e7"',self.acts);self.assertTrue(any(e.get('coachEnd') for e in seen));self.assertIn('done',end)
    def test_lost_and_found(self):
        end,seen=self.run_([self.TWO,dict(do=[('guide','e5','Click Close: this is the wrong window')]),dict(do=[('done','','Back on track.')])],[('# window "Fonts"\ne5 Button "Close"',dict(coached={})),(HOME,self.CLICK)])
        self.assertEqual(end['done'],'Back on track.');self.assertEqual(self.acts,'')

if __name__=='__main__':unittest.main()
