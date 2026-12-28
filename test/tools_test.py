"""Flick's own tools on a made-up home folder: what they change, what they refuse, and what Undo brings back."""
import json, os, shutil, subprocess, sys, tempfile, threading, time, unittest
from datetime import datetime, timedelta
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1];sys.path.insert(0,str(ROOT))
os.environ.update(FLICK_NO_INDEX='1',FLICK_PLAIN='1')
import kit, files, journal, live, papers, person, taught, hands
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
    def test_a_new_folder_lands_where_they_said_and_can_be_undone(self):
        before=tree(self.home);made=self.use('files.folder',name='Holiday photos');self.assertTrue(made.ok);self.assertTrue((self.home/'Desktop/Holiday photos').is_dir())
        again=self.use('files.folder',name='Holiday photos',inside='Desktop');self.assertTrue(again.ok);self.assertIn('already',again.text);self.assertFalse(again.undoable)
        self.assertTrue(self.use('undo').ok);self.assertFalse((self.home/'Desktop/Holiday photos').exists())
        self.assertTrue(self.use('files.folder',name='Tax 2026',inside='documents').ok);self.assertTrue((self.home/'Documents/Tax 2026').is_dir())
        # Something was put in it since, so it is theirs.
        self.make('Documents/Tax 2026/bill.pdf','x');self.use('undo');self.assertTrue((self.home/'Documents/Tax 2026/bill.pdf').exists())
        for bad in ('','a/b','../up','.hidden'):self.assertFalse(self.use('files.folder',name=bad).ok,bad)
        self.assertFalse(self.use('files.folder',name='x',inside='/System').ok)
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
    def test_undo_follows_the_result_even_when_another_flick_has_worked_since(self):
        import desk
        a=self.make('Downloads/a.pdf');b=self.make('Downloads/b.pdf')
        first=self.use('files.move',paths=[str(a)],to='Desktop')
        second=self.use('files.move',paths=[str(b)],to='Desktop')
        self.assertEqual(first.undoable,second.undoable.replace('b.pdf','a.pdf'))
        self.assertTrue(desk.main(['undo',first.undo_id])['ok'])
        self.assertTrue(a.exists());self.assertFalse(b.exists())
        self.assertFalse(desk.main(['undo',first.undo_id])['ok']);self.assertFalse(b.exists())
    def test_undo_spares_same_size_replacements_and_edits(self):
        for tool in ('files.move','files.gather'):
            for swap in (True,False):
                with self.subTest(tool=tool,swap=swap):
                    name=tool+str(swap);src=self.make('Downloads/'+name,'one',2)
                    self.assertTrue(self.use(tool,paths=[str(src)],to='Desktop').ok)
                    dst=self.home/'Desktop'/name
                    if swap:self.make('new','two').replace(dst)
                    else:dst.write_text('two')
                    # A file that was only moved goes back with what they wrote in it. Nothing is lost by that.
                    back=self.use('undo').ok;self.assertEqual(back,tool=='files.move' and not swap);self.assertEqual((src if back else dst).read_text(),'two')
    def test_duplicates_are_checked_again_after_yes(self):
        for change in ('original','copy','missing'):
            with self.subTest(change=change):
                folder='Downloads/'+change
                a=self.make(folder+'/a.txt','abc');b=self.make(folder+'/a copy.txt','abc')
                ask=self.use('files.clear_copies',folder=folder,allow=False).ask
                if change=='missing':a.unlink()
                else:(a if change=='original' else b).write_text('xyz')
                try:said=ask.go(kit.Job()).text
                except kit.Refused as no:said=str(no)
                self.assertTrue(b.exists());self.assertIn('changed',said)
    def test_a_missing_drive_has_no_parent(self):
        import ntpath
        from unittest.mock import patch
        src=str(self.make('Downloads/a.txt'));target=r'D:\away'
        for tool in ('files.move','files.gather'):
            with self.subTest(tool=tool),patch.object(files,'place',return_value=target),patch.object(files,'exact',return_value=src),patch.object(files,'allowed'),patch.object(files,'movable',return_value=''),patch.object(files,'cloud',return_value=''),patch.object(os.path,'dirname',side_effect=[ntpath.dirname(target+'\\a.txt'),ntpath.dirname(target),ntpath.dirname('D:\\')]):
                reply=self.use(tool,paths=[src],to=target)
                self.assertIn('drive',reply.text.lower())
    def test_a_private_session_leaves_no_names_behind(self):
        import desk,journal
        a=self.make('Downloads/a.pdf');self.make('Downloads/b.pdf')
        self.assertTrue(self.use('files.move',paths=[str(self.down/'b.pdf')],to='Desktop').ok)
        self.assertTrue(self.use('files.move',paths=[str(a)],to='Desktop',job=kit.Job(private=True)).ok)
        self.assertEqual(len(journal.entries()),2);desk.main(['private-over'])
        self.assertEqual(len(journal.entries()),1);self.assertNotIn('a.pdf',Path(journal.path()).read_text())
    def test_a_folder_that_was_only_copied_is_not_called_moved(self):
        import errno
        from unittest.mock import patch
        self.make('Downloads/Trip/a.txt')
        class Far:
            def renamex_np(self,*_):return -1
        with patch.object(files.ctypes,'CDLL',return_value=Far()),patch.object(files.ctypes,'get_errno',return_value=errno.EXDEV):
            reply=self.use('files.move',paths=[str(self.down/'Trip')],to='Desktop')
        self.assertTrue((self.down/'Trip/a.txt').exists());self.assertTrue((self.home/'Desktop/Trip/a.txt').exists())
        self.assertIn('copied, not moved',reply.done);self.assertNotIn('Moved',reply.done)
        self.assertTrue(self.use('undo').ok);self.assertEqual([p.name for p in self.down.iterdir()],['Trip']);self.assertFalse((self.home/'Desktop/Trip').exists())
    def test_undo_only_takes_away_what_flick_put_there(self):
        # Stopped before anything moved, and then somebody made a file of the same size at that very name.
        a=self.make('Downloads/a.txt','A'*100);n=iter([False]);job=kit.Job(stopped=lambda:next(n,True))
        def stop():raise kit.Stopped()
        job.check=stop;self.assertFalse(self.use('files.move',paths=[str(a)],to='Desktop',job=job).ok)
        mine=self.make('Desktop/a.txt','B'*100);self.use('undo');self.assertEqual(mine.read_text(),'B'*100);self.assertTrue(a.exists())
        # Two to copy, stopped after the first. The second name is theirs.
        x=self.make('Downloads/x.txt','x');y=self.make('Downloads/y.txt','y');job=kit.Job();seen=[]
        def once():
            seen.append(1)
            if len(seen)>1:raise kit.Stopped()
        job.check=once;reply=self.use('files.gather',paths=[str(x),str(y)],to='Documents',job=job);self.assertFalse(reply.ok);self.assertTrue(reply.undo_id)
        mine=self.make('Documents/y.txt','mine');got=self.use('undo');self.assertTrue(got.ok,got.text)
        self.assertEqual(mine.read_text(),'mine');self.assertFalse((self.home/'Documents/x.txt').exists())
    def test_without_proof_undo_leaves_it(self):
        # The disk was full, or Flick stopped, before it could write down what it had made.
        from unittest.mock import patch
        a=self.make('Downloads/a.txt')
        with patch.object(files,'look_of',side_effect=OSError(28,'full')):reply=self.use('files.gather',paths=[str(a)],to='Desktop')
        self.assertTrue(reply.ok);self.assertFalse(self.use('undo').ok);self.assertTrue((self.home/'Desktop/a.txt').exists())
        self.assertEqual(len(os.listdir(kit.data('undo-made'))),0)
    def test_another_flick_keeps_a_private_undo(self):
        from unittest.mock import patch
        a=self.make('Downloads/a.pdf')
        with patch.dict(os.environ,FLICK_APP=str(os.getpid()),FLICK_PILL='one'):self.assertTrue(self.use('files.move',paths=[str(a)],to='Desktop',job=kit.Job(private=True)).ok)
        journal.forget_private();self.assertEqual(len(journal.entries()),1)
        import desk
        desk.main(['private-over',str(os.getpid()),'two']);self.assertEqual(len(journal.entries()),1)
        desk.main(['private-over',str(os.getpid()),'one']);self.assertEqual(len(journal.entries()),0)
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
    def test_each_detail_is_asked_for_by_its_own_name(self):
        for words,want in (('Enter my email address',{'email'}),('enter my first name',{'first name'}),('put my surname and phone number in',{'last name','phone'}),('type my zip code',{'postcode'})):self.assertEqual(person.allowed(words),want,words)
        self.assertIn('street',person.allowed('put my email and address in'));self.assertIn('postcode',person.allowed('fill it in with my details'))
    def test_a_yes_for_one_form_is_not_for_the_next(self):
        # The same words, another time.
        person.GIVEN.clear();first=kit.Job(words='Fill this form',request='r1',app=lambda q:[person.save(n,'PA123456') for n in q['names']] and dict(ok=True));kit.call('me.ask',dict(names=['passport']),first)
        self.assertIn(('r1','passport'),person.GIVEN);self.assertNotIn(('r2','passport'),person.GIVEN)
    def test_secrets_are_refused(self):
        for n,v in (('password','hunter2'),('bank pin','1234'),('verification code','991122'),('visa','4111 1111 1111 1111'),('card number','1')):self.assertFalse(self.use('me.save',name=n,value=v).ok,n)
        self.assertFalse(os.path.exists(person.path()))
    def test_private_mode_saves_nothing(self):
        for name,args in (('me.save',dict(name='phone',value='1')),('memory.save',dict(note='x')),('taught.save',dict(name='x',request='y'))):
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
    def test_pdf_consent_is_for_the_requested_detail(self):
        form=self.down/'Library form.pdf';person.keep({'phone':'0412345678','email':'a@example.com'})
        field=next(f['name'] for f in hands.ask('read',paths=[str(form)])['files'][0]['fields'] if f['kind']=='text' and not papers.PROMISE.search(f['label']+f['name']) and not f.get('limit'))
        def fill(words,name):return self.use('papers.fill',path=str(form),values={field:'{me.'+name+'}'},job=kit.Job(words=words),allow=False)
        ask=fill('put my phone number in','email').ask
        self.assertTrue(ask);self.assertIn('email',ask.question);self.assertFalse((self.down/'Library form (filled).pdf').exists())
        self.assertTrue(fill('put my phone number in','phone').done)
        self.assertTrue(fill('fill in this form with my details','email').done)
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
    def test_unclear_answers_create_no_copy_and_explicit_values_survive(self):
        form=self.down/'Library form.pdf'
        before=tree(self.home)
        for answers in ({'chkConcession':'maybe'},{'txtName':'Sam','Full name':'Alex'}):
            self.assertFalse(self.use('papers.fill',path=str(form),values=answers).ok)
            self.assertEqual(tree(self.home),before)
        for tick in ('yes','no'):
            answers={'txtName':"Zoë O’Neil",'txtPhone':'+61 400 111 222','chkConcession':tick}
            result=self.use('papers.fill',path=str(form),values={**answers,'chkDeclare':'yes'})
            self.assertTrue(result.ok,result.text)
            copy=self.down/'Library form (filled).pdf'
            fields={f['name']:f['value'] for f in hands.ask('read',paths=[str(copy)])['files'][0]['fields']}
            self.assertEqual(fields,{**answers,'txtDOB':'','txtSuburb':'','chkDeclare':'no'})
            contents=copy.read_bytes()
            self.assertTrue(self.use('undo').ok)
            self.assertEqual({k:v for k,v in tree(self.home).items() if not k.startswith('.Trash/')},before)
            self.assertIn(contents,[p.read_bytes() for p in (self.home/'.Trash').glob('*.pdf')])
    def test_form_options_are_not_guessed_from_a_substring(self):
        field=dict(kind='list',label='Branch',name='branch',options=['North Bay','North Beach'])
        for value in ('North','Bay','?'):
            with self.assertRaises(kit.Refused):papers.field_value(field,value)
        self.assertEqual(papers.field_value(field,'north bay'),'North Bay')
    def test_a_photo_of_paper_can_be_read(self):self.assertGreater(len(self.use('papers.read',paths=[str(self.down/'IMG_4471.png')]).text),60)

class Taught(Home):
    STEP=dict(tool='files.sort',args=dict(folder='Downloads'))
    def save(self,**kw):
        reply=self.use('taught.save',**dict(dict(name='Tidy up',steps=[self.STEP]),**kw));self.assertTrue(reply.ok,reply.text);return taught.everything()[-1]
    def test_it_is_kept_and_found_by_name(self):
        self.save();self.save(name='Rent',steps=[],request='Open the bank and find the rent page.')
        self.assertIn('Tidy up; Rent',taught.line());self.assertIn('files.sort',self.use('taught.use',name='tidy').text);self.assertIn('rent page',self.use('taught.use',name='RENT').text)
        self.assertFalse(self.use('taught.use',name='holiday').ok)
    def test_teaching_again_replaces_it(self):
        self.save();self.save(name='tidy UP',steps=[],request='Another way.');self.assertEqual([r['request'] for r in taught.everything()],['Another way.'])
    def test_doing_it_changes_nothing_by_itself(self):
        """Learning is not a permission: the steps go back to the ordinary tools, which still ask."""
        self.make('Downloads/a.pdf');self.save();self.use('taught.use',name='tidy up');self.assertTrue((self.down/'a.pdf').exists())
    def test_what_cannot_be_kept(self):
        for steps in ([dict(tool='files.back',args={})],[dict(tool='taught.save',args={})],[dict(tool='files.sort',args={})],['x']):self.assertFalse(kit.call('taught.save',dict(name='n',steps=steps),kit.Job()).ok)
        for kw in (dict(),dict(steps=[self.STEP],request='both')):self.assertFalse(kit.call('taught.save',dict(name='n',**kw),kit.Job()).ok)
        for words in ('i like this but not today, keep it for me so i can find it again','call this one Winter by the sea','save this for later, im not buying it now'):self.assertFalse(kit.call('taught.save',dict(name='n',request='x'),kit.Job(words=words)).ok,words)
        for words in ('learn how i send the invoice','from now on when i say tidy up do this','remember how to do that','done They just showed you.','do this every friday'):
            self.assertTrue(kit.call('taught.save',dict(name='n',request='x'),kit.Job(words=words)).ok,words);taught.store([])
        self.assertFalse(kit.call('taught.save',dict(name=' ',request='x'),kit.Job()).ok);self.assertEqual(taught.everything(),[])
    def test_forgetting(self):
        self.save();self.assertTrue(self.use('taught.forget',name='tidy up').ok);self.assertEqual(taught.main(['list'])['taught'],[])
        r=self.save();self.assertEqual(taught.main(['forget',r['id']])['taught'],[])
    def test_a_damaged_list_is_kept_aside(self):
        Path(taught.path()).write_text('[{"id":');self.assertEqual(taught.everything(),[]);self.save();self.assertTrue(Path(taught.path()+'.damaged').exists())
    def test_when_a_job_comes_round(self):
        import later
        from datetime import datetime
        now=datetime(2027,3,1)
        for at,every,first,days in (('2027-01-31 08:00','monthly',datetime(2027,3,31,8),None),('2027-01-31 08:00','every month',datetime(2027,3,31,8),None),('2027-03-02 08:00','every week',datetime(2027,3,2,8),[1]),('2027-03-02 08:00','every morning',datetime(2027,3,2,8),list(range(7)))):
            how=later.rule(every);self.assertEqual(later.first(at,how,now),first,every);self.assertEqual(how.get('days'),days,every)
    def test_later_goes_to_the_clock_or_is_never_promised(self):
        for words in ('remind me at 8 to take my tablets','do that every friday at 5','sort new files daily','back this up weekly','do it every morning','do it every afternoon','do it every evening','do it every night','do it every month','do it every hour','do it every 2 hours','do it every weekend','do it every weekday'):self.assertIn('later.add' if 'later.add' in kit.TOOLS else 'Never say it will',taught.later(words),words)
        for words in ("every week","every morning",'every afternoon','every evening','every night','every month','every hour','every 2 hours','every weekend','every weekday'):self.assertTrue(__import__('later').rule(words),words)
        for words in ('sort my downloads','open Friday’s notes','what is every one of these buttons','put my reminders in order'):self.assertEqual(taught.later(words),'',words)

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
