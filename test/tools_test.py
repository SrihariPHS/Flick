"""Flick's own tools on a made-up home folder: what they change, what they refuse, and what Undo brings back."""
import json, os, shutil, subprocess, sys, tempfile, threading, time, unittest
from datetime import datetime, timedelta
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1];sys.path.insert(0,str(ROOT))
os.environ.update(FLICK_NO_INDEX='1',FLICK_PLAIN='1')
import kit, files, journal, live, papers, person, routines, hands
kit.load()

def tree(home):return {str(p.relative_to(home)):p.read_bytes() for p in home.rglob('*') if p.is_file() and '.data' not in p.parts}
class Home(unittest.TestCase):
    def setUp(self):
        self.folder=tempfile.TemporaryDirectory();self.home=Path(os.path.realpath(self.folder.name))/'home';self.down=self.home/'Downloads'
        for d in ('Downloads','Documents','Desktop','.Trash'):(self.home/d).mkdir(parents=True)
        os.environ.update(FLICK_HOME_FOLDER=str(self.home),FLICK_DATA=str(self.home/'.data'),FLICK_TRASH=str(self.home/'.Trash'));person._kept=(None,None)
    def tearDown(self):
        for k in ('FLICK_HOME_FOLDER','FLICK_DATA','FLICK_TRASH'):os.environ.pop(k,None)
        self.folder.cleanup()
    def make(self,name,text='x',days=0):
        p=self.home/name;p.parent.mkdir(parents=True,exist_ok=True);p.write_text(text)
        if days:t=time.time()-days*86400;os.utime(p,(t,t))
        return p
    def use(self,name,/,allow=True,job=None,**args):
        """Run a tool the way the bridge does: a question first when it has one, then the work."""
        job=job or kit.Job();reply=kit.call(name,args,job);self.asked=reply.ask
        if reply.ask and allow:
            try:reply=kit.settle(reply.ask.go(job),job,True)
            except BaseException as problem:reply=kit.trouble(problem,job)
        return reply

class Calls(Home):
    def test_arguments_the_way_models_write_them(self):
        self.assertEqual(kit.arguments('files.find','invoice'),dict(words='invoice'))
        self.assertEqual(kit.arguments('files.find','{"words":"a","limit":"12"}')['limit'],12)
        self.assertEqual(kit.arguments('files.find','{"words":"a","limit":null}')['limit'],30)
        self.assertEqual(kit.arguments('papers.read','{"paths":"~/a.pdf"}')['paths'],['~/a.pdf'])
        for name,text in (('files.sort','{}'),('files.find','{"word":"a"}'),('files.find','{"words":'),('files.nothing','{}'),('files.find','{"words":"a","limit":"many"}')):
            self.assertFalse(kit.call(name,text,kit.Job()).ok,(name,text))
    def test_undo_only_tools_are_closed_to_the_model(self):
        self.assertNotIn('files.back',kit.menu());self.assertFalse(kit.call('files.back',dict(moves=[]),kit.Job()).ok)
    def test_a_broken_tool_becomes_words(self):
        kit.TOOLS['test.bad']=kit.Tool('test.bad','x',lambda job:1/0,kit.READ,'',None)
        try:reply=kit.call('test.bad','{}',kit.Job())
        finally:del kit.TOOLS['test.bad']
        self.assertFalse(reply.ok);self.assertIn('ZeroDivisionError',reply.text)
    def test_reads_run_together_and_cancelled_ones_do_not_report(self):
        got=[];crew=kit.Crew(got.append);gate=threading.Barrier(2,timeout=5)
        kit.TOOLS['test.wait']=kit.Tool('test.wait','x',lambda job:str(gate.wait() is not None),kit.READ,'',None)
        def forever(job):
            while True:job.check();time.sleep(.01)
        kit.TOOLS['test.long']=kit.Tool('test.long','x',forever,kit.READ,'Long one',None)
        try:
            ticket=crew.start([('test.wait','{}'),('test.wait','{}')]);end=time.time()+5
            while not any('replies' in m for m in got) and time.time()<end:time.sleep(.01)
            self.assertEqual([r.ok for r in next(m for m in got if 'replies' in m)['replies']],[True,True])
            old=crew.start([('test.long','{}')]);time.sleep(.05);crew.cancel();time.sleep(.1)
            self.assertNotEqual(crew.ticket,old);late=[m for m in got if m.get('ticket')==old and 'replies' in m]
            self.assertTrue(all(not r.ok for m in late for r in m['replies']))
        finally:del kit.TOOLS['test.wait'],kit.TOOLS['test.long']

class Files(Home):
    def test_sort_then_undo_leaves_everything_as_it_was(self):
        for n in ('a.jpg','b.pdf','c.zip','.hidden','film.mov.crdownload'):self.make('Downloads/'+n,n)
        self.make('Downloads/Kept/inside.pdf','in');before=tree(self.home)
        self.assertTrue(self.use('files.sort',folder='Downloads').ok);after=tree(self.home)
        self.assertIn('Downloads/Pictures/a.jpg',after);self.assertIn('Downloads/film.mov.crdownload',after);self.assertIn('Downloads/Kept/inside.pdf',after)
        self.assertTrue(self.use('undo').ok);self.assertEqual(tree(self.home),before);self.assertFalse((self.down/'Pictures').exists())
    def test_a_move_never_lands_on_another_file(self):
        self.make('Downloads/a.txt','new');self.make('Documents/a.txt','old')
        self.assertTrue(self.use('files.move',paths=['Downloads/a.txt'],to='Documents').ok)
        self.assertEqual((self.home/'Documents/a.txt').read_text(),'old');self.assertEqual((self.home/'Documents/a 2.txt').read_text(),'new')
    def test_many_files_are_shown_first_and_no_means_no(self):
        for i in range(30):self.make(f'Downloads/{i}.pdf',str(i))
        before=tree(self.home);reply=self.use('files.sort',allow=False,folder='Downloads')
        self.assertTrue(reply.ask.lines);self.assertEqual(tree(self.home),before)
    def test_stopped_half_way_can_still_be_undone(self):
        for i in range(12):self.make(f'Downloads/{i}.pdf',str(i))
        before=tree(self.home);n=[0];real=files.carry
        def carry(a,b):
            n[0]+=1
            if n[0]==6:raise kit.Stopped()
            real(a,b)
        files.carry=carry
        try:reply=self.use('files.sort',folder='Downloads')
        finally:files.carry=real
        self.assertFalse(reply.ok);self.assertTrue(reply.undoable);self.assertNotEqual(tree(self.home),before)
        self.assertTrue(self.use('undo').ok);self.assertEqual(tree(self.home),before)
    def test_killed_half_way_can_be_undone_after_a_restart(self):
        for i in range(8):self.make(f'Downloads/{i}.pdf',str(i))
        before=tree(self.home)
        code='import os,kit,files;kit.load();n=[0];real=files.carry\ndef carry(a,b):\n n[0]+=1\n if n[0]==4:os._exit(9)\n real(a,b)\nfiles.carry=carry\nkit.call("files.sort",dict(folder="Downloads"),kit.Job())'
        self.assertEqual(subprocess.run([sys.executable,'-c',code],cwd=ROOT,env=dict(os.environ)).returncode,9)
        self.assertNotEqual(tree(self.home),before);self.assertTrue(self.use('undo').ok);self.assertEqual(tree(self.home),before)
    def test_undo_leaves_what_changed_since(self):
        self.make('Downloads/a.pdf','one');self.use('files.sort',folder='Downloads');moved=self.down/'Documents/a.pdf'
        moved.unlink();self.make('Downloads/Documents/a.pdf','something quite different')
        reply=self.use('undo');self.assertFalse(reply.ok);self.assertEqual(moved.read_text(),'something quite different');self.assertTrue(journal.last())
    def test_places_that_must_not_be_touched(self):
        self.make('Library/x.txt');self.make('.ssh/id','k');self.make('Projects/app/.git/HEAD');self.make('Projects/app/a.txt')
        for args in (dict(paths=['Library/x.txt'],to='Desktop'),dict(paths=['.ssh/id'],to='Desktop'),dict(paths=['Downloads'],to='Desktop'),dict(paths=['/etc/hosts'],to='Desktop')):
            self.assertFalse(self.use('files.move',**args).ok,args)
        for p in ('Downloads','~','Library','/etc/hosts'):self.assertFalse(kit.call('files.trash',dict(paths=[p]),kit.Job()).ask,p)
        self.assertFalse(self.use('files.sort',folder='Projects/app').ok);self.assertFalse(self.use('files.sort',folder='~').ok)
    def test_copies_keep_the_original_and_names_alone_prove_nothing(self):
        self.make('Downloads/a.jpg','same',9);self.make('Downloads/a copy.jpg','same',1);self.make('Downloads/a (1).jpg','not the same',1)
        with fake_hands():reply=self.use('files.clear_copies',folder='Downloads')
        self.assertTrue(self.asked);self.assertTrue(reply.ok,reply.text)
        self.assertEqual({p.name for p in self.down.iterdir()},{'a.jpg','a (1).jpg'})
    def test_find_by_name_by_what_is_inside_and_by_another_word(self):
        self.make('Documents/scan1.txt','RESIDENTIAL TENANCY AGREEMENT ends 28 February');self.make('Documents/Résumé 2026.txt','work')
        self.assertIn('scan1.txt',self.use('files.find',words='lease agreement').text);self.assertIn('2026.txt',self.use('files.find',words='my resume').text)
        self.assertIn('Nothing found',self.use('files.find',words='zebra').text)
        self.make('Documents/old bill.txt','x',400);self.assertIn('Nothing from that time',self.use('files.find',words='bill',after='7 days').text)
    @unittest.skipUnless((ROOT/'runtime/build/blood/sizes').exists(),'the Blood measurer is not built')
    def test_the_fast_measurer_agrees_with_python(self):
        for i in range(40):self.make(f'Documents/d{i%7}/e{i%3}/{i}é.bin','z'*(i*997))
        os.symlink(self.home,self.home/'Documents/loop');out=subprocess.run([ROOT/'runtime/build/blood/sizes','20000','0',self.home/'Documents'],stdout=subprocess.PIPE,check=True).stdout.split(b'\0')
        sizes=[os.lstat(p).st_blocks*512 for p in (self.home/'Documents').rglob('*') if p.is_file() and not p.is_symlink()]
        self.assertEqual(int(out[-2].split(b'\t')[2]),sum(sizes));self.assertEqual(len(out)-2,sum(s>=20000 for s in sizes))
        self.assertTrue(all(os.path.exists(r.split(b'\t',3)[3]) for r in out[:-2]))
    def test_the_wrong_kind_still_finds_it(self):
        self.make('Downloads/Water bill.txt');got=self.use('files.find',words='bill',kind='pdf').text
        self.assertIn('None of that kind',got);self.assertIn('Water bill.txt',got)

class fake_hands:
    """The Trash, without macOS."""
    def __enter__(self):
        self.real=hands.trash
        def trash(paths):
            now=[]
            for p in paths:
                t=files.free_name(os.path.join(os.environ['FLICK_TRASH'],os.path.basename(p)));os.rename(p,t);now.append(t)
            return now
        hands.trash=trash
    def __exit__(self,*_):hands.trash=self.real

class Details(Home):
    def test_only_the_name_reaches_a_model(self):
        self.assertTrue(self.use('me.save',name='mobile number',value='0412 345 678').ok);self.assertIn('{me.phone}',person.line());self.assertNotIn('0412',person.line())
        self.assertEqual(person.real('call {me.phone}'),'call 0412 345 678');self.assertEqual(person.mask('e1 TextField = "0412345678"'),'e1 TextField = "{me.phone}"')
        with self.assertRaises(kit.Refused):person.real('{me.passport}')
    def test_secrets_are_refused(self):
        for n,v in (('password','hunter2'),('bank pin','1234'),('verification code','991122'),('visa','4111 1111 1111 1111'),('card number','1')):self.assertFalse(self.use('me.save',name=n,value=v).ok,n)
        self.assertFalse(os.path.exists(person.path()))
    def test_private_mode_saves_nothing(self):
        for name,args in (('me.save',dict(name='phone',value='1')),('memory.save',dict(note='x')),('routines.save',dict(name='x',when='every day 9am',remind='y'))):
            self.assertFalse(kit.call(name,args,kit.Job(private=True)).ok,name)

class Forms(Home):
    @classmethod
    def setUpClass(cls):
        if not hands.path() and sys.platform=='darwin' and shutil.which('swiftc'):
            cls.built=tempfile.mkdtemp();out=os.path.join(cls.built,'Hands')
            subprocess.run(['swiftc','-parse-as-library','-swift-version','5',str(ROOT/'Hands.swift'),'-o',out],check=True,stderr=subprocess.DEVNULL);os.environ['FLICK_HANDS']=out
    def setUp(self):
        super().setUp()
        if not hands.path():self.skipTest('needs the Mac helper')
        for f in (ROOT/'test/papers').iterdir():shutil.copy(f,self.down/f.name)
    def test_a_form_is_filled_in_a_copy_and_promises_are_left(self):
        form=self.down/'Library form.pdf';original=form.read_bytes();text=self.use('papers.read',paths=[str(form)]).text;self.assertIn('It is a form',text)
        fields=[f for f in hands.ask('read',paths=[str(form)])['files'][0]['fields']];first=next(f for f in fields if f['kind']=='text' and not papers.PROMISE.search(f['label']+f['name']) and not f.get('limit'))
        self.use('me.save',name='full name',value='Rosa Lind');reply=self.use('papers.fill',path=str(form),values={first['name']:'{me.full name}'})
        self.assertTrue(reply.ok,reply.text);self.assertEqual(form.read_bytes(),original);copy=self.down/'Library form (filled).pdf'
        self.assertIn('Rosa Lind',[f['value'] for f in hands.ask('read',paths=[str(copy)])['files'][0]['fields']]);self.assertIn('Nothing was sent',reply.done)
        promise=[f['name'] for f in fields if papers.PROMISE.search(f['label']+' '+f['name'])]
        if promise:self.assertFalse(self.use('papers.fill',path=str(form),values={promise[0]:'yes'}).ok)
        self.assertFalse(self.use('papers.fill',path=str(form),values={'Shoe size of the cat':'9'}).ok)
        self.assertTrue(self.use('undo').ok);self.assertFalse(copy.exists())
    def test_a_photo_of_paper_can_be_read(self):self.assertGreater(len(self.use('papers.read',paths=[str(self.down/'IMG_4471.png')]).text),60)

class Routines(Home):
    def test_when(self):
        said=lambda t:routines.said(routines.read_when(t))
        self.assertEqual(said('every friday 5pm'),'Every Friday at 5 pm');self.assertEqual(said('weekdays 9am'),'Every weekday at 9 am');self.assertEqual(said('daily 17:30'),'Every day at 5:30 pm')
        self.assertIn('Downloads',said('new pdf in Downloads'))
        for bad in ('every blue moon','every day 25:00','on 2020-01-01 9am','on 2027-02-31 9am','every month 9am','new pdf in Nowhere','every day 5'):
            with self.assertRaises(kit.Refused,msg=bad):routines.read_when(bad)
    def test_short_months_and_clock_changes(self):
        monthly=dict(on='month',day=31,hour=9,minute=0);self.assertEqual(routines.nearest(monthly,datetime(2027,2,3)),datetime(2027,2,28,9))
        daily=dict(on='days',days=list(range(7)),hour=2,minute=30)
        for day in (datetime(2027,4,4),datetime(2027,10,3)):self.assertEqual(routines.nearest(daily,day-timedelta(hours=1)),day.replace(hour=2,minute=30)) # Sydney's clocks change on these
    def save(self,**kw):
        reply=self.use('routines.save',**dict(dict(name='Tidy',when='every day 9am',steps=[dict(tool='files.sort',args=dict(folder='Downloads'))]),**kw));self.assertTrue(reply.ok,reply.text);return routines.everything()[-1]
    def test_each_time_runs_once_however_often_it_is_asked(self):
        r=self.save();routines.change(r['id'],made=time.time()-3*86400);now=datetime.now().replace(hour=9,minute=5)
        got=[];ts=[threading.Thread(target=lambda:got.extend(routines.claim(now))) for _ in range(6)]
        for t in ts:t.start()
        for t in ts:t.join()
        self.assertEqual(len(got),1);self.assertEqual(routines.claim(now),[]);self.assertEqual(len(routines.claim(now+timedelta(days=1))),1)
    def test_too_late_is_reported_not_run(self):
        r=self.save();routines.change(r['id'],made=time.time()-3*86400);self.assertEqual(routines.claim(datetime.now().replace(hour=23,minute=30)),[]);self.assertIn('Missed',routines.everything()[0]['last']['said'])
    def test_it_does_exactly_what_was_agreed(self):
        self.make('Downloads/a.pdf');self.save();out=routines.run(routines.everything());self.assertTrue(out[0]['ok']);self.assertTrue((self.down/'Documents/a.pdf').exists());self.assertTrue(self.use('undo').ok)
        for steps in ([dict(tool='files.back',args={})],[dict(tool='routines.save',args={})],[dict(tool='files.sort',args={})],['x']):self.assertFalse(kit.call('routines.save',dict(name='n',when='every day 9am',steps=steps),kit.Job()).ok,steps)
    def test_throwing_away_still_waits_for_a_yes(self):
        self.make('Downloads/a.zip');self.save(steps=[dict(tool='files.trash',args=dict(paths=['Downloads/a.zip']))]);out=routines.run(routines.everything())
        self.assertFalse(out[0]['ok']);self.assertTrue((self.down/'a.zip').exists());self.assertIn('needs your OK',out[0]['said'])
    def test_a_new_file_counts_once(self):
        self.save(when='new pdf in Downloads',steps=[dict(tool='files.move',args=dict(paths=['{file}'],to='Documents/Bills'))]);time.sleep(.02)
        self.make('Downloads/bill.pdf');self.make('Downloads/half.pdf.crdownload');self.make('Downloads/photo.jpg')
        rows=routines.arrived(str(self.down),[p.name for p in self.down.iterdir()]);self.assertEqual([os.path.basename(r['file']) for r in rows],['bill.pdf']);self.assertEqual(routines.arrived(str(self.down),['bill.pdf']),[])
        self.assertTrue(routines.run(rows)[0]['ok']);self.assertTrue((self.home/'Documents/Bills/bill.pdf').exists())
    def test_a_damaged_list_is_kept_aside(self):
        Path(routines.path()).write_text('[{"id":');self.assertEqual(routines.everything(),[]);self.save();self.assertTrue(Path(routines.path()+'.damaged').exists())

class Lane(unittest.TestCase):
    def test_typed_words_do_not_prove_a_save(self):
        before='# window "New"\ne1 TextField "Name"\ne2 Button "Save"';after='# window "New"\ne1 TextField "Name" = "Fern"\ne2 Button "Save"'
        steps=[dict(set='e1',value='Fern'),dict(click='e2')]
        self.assertTrue(live.echoed(('if','Fern'),steps,before,after));self.assertFalse(live.echoed(('if','Fern'),steps[:1],before,after))
        self.assertFalse(live.echoed(('if','Fern'),steps,before,'# window "Fern"\ne9 Heading "Fern"'))
    def test_a_first_step_starts_a_round(self):lane=live.Live('A');lane.keep([dict(click='e1')]);self.assertEqual(lane.steps,[dict(click='e1')])
    def test_a_no_is_not_argued_with(self):
        for verb in ('say','ask'):
            lane=live.Live('A','# window "A"\ne1 Button "Open Harbour"');lane.end=(verb,'I can’t store or remember bank passwords.');self.assertEqual(lane.judge()[0],'finish',verb)
        lane=live.Live('A','# window "A"');lane.end=('say','I can’t find that button.');self.assertEqual(lane.judge()[0],'continue')
    def test_claiming_a_thing_nobody_did_goes_back(self):
        for text,want in (('I’ve opened Wi-Fi settings so you can check.','continue'),('No fault found. I moved nothing.','finish'),('I haven’t opened it. The router is fine.','finish')):
            lane=live.Live('A','# window "A"',question=True);lane.checked=True;lane.end=('say',text);self.assertEqual(lane.judge()[0],want,text)
        lane.acted=True;lane.end=('say','I opened it.');self.assertNotIn('You wrote that you did',str(lane.judge()))
    def test_a_name_that_is_no_app_keeps_the_place(self):
        lane=live.Live('Folio','# window "Folio"');lane.previous,lane.app='Folio','Harbour'
        lane.record('open',dict(app='Harbour'),False,'no installed app matching "Harbour" (see apps)');self.assertEqual((lane.app,lane.view),('Folio','# window "Folio"'));self.assertIn('item, tab or window in Folio',lane.halt)
    def test_their_own_papers(self):
        for words,view,want in (('when does my lease end','e1 Button "New card"',True),('when does my lease end','Lease for 12 Elm St',False),('how much is 3 plus 4','',False),('what is on my screen','',False),('close this window','',False),('what happened to my wifi','',False),('where is my sound output setting','',False)):self.assertEqual(live.elsewhere(words,view),want,words)

class OwnWork(unittest.TestCase):
    """The careful route rests on what Flick's own tools found, and never shows a note meant for the assistant."""
    def run_it(self,events):
        import agent
        with tempfile.TemporaryDirectory() as d:
            trace=os.path.join(d,'trace');Path(trace).write_text(''.join(json.dumps(e)+'\n' for e in events));asked=[]
            was,agent.decide=agent.decide,lambda *a,**k:asked.append(1) or dict(verdict='uncertain',evidence='',method='',remaining='Confirm that the real ~/Downloads was sorted.')
            try:
                r=agent.Recovery();got=r.evaluate({},True,dict(text='sort it'),dict(route='computer',risk='reversible',basis='none',goal='sort',remaining=''),dict(outcome='done',done='Sorted 21 files.',quote='',alternative=''),'sort it',trace)
            finally:agent.decide=was
            return agent.settle(got),asked
    def test_a_tool_that_checked_itself_is_not_judged_again(self):
        got,asked=self.run_it([dict(tool='use files.sort',changed=True,failed=False,observation=True,text='Sorted 21 files')])
        self.assertEqual((got['outcome'],got['done'],asked),('verified','Sorted 21 files.',[]))
    def test_a_failed_tool_or_a_click_still_is(self):
        for extra in (dict(tool='use files.sort',changed=False,failed=True,text='No'),dict(tool='act',text='did: click')):
            got,asked=self.run_it([dict(tool='use files.find',changed=False,failed=False,text='x'),extra]);self.assertNotEqual(got['outcome'],'verified');self.assertNotIn('Confirm that',got['done'])

if __name__=='__main__':unittest.main()
