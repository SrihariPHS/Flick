"""Background work on cu-core 3: every confirmation Flick asks for today still comes, and old IDs press nothing."""
import json, os, re, socket, sys, tempfile, threading, time, unittest
sys.path.insert(0,os.path.join(os.path.dirname(os.path.abspath(__file__)),'..'))
import cu3, foreground
from foreground import CONTROL, STOP, consequence, window_titles, window_change

def dial(path):
    link=socket.socket(socket.AF_UNIX);link.connect(path);return link
def seen_in(view):return {m[1]:(m[2],m[3]) for m in map(CONTROL.match,view.splitlines()) if m}
def asks(text,step,data=None,words=''):
    view=cu3.translate(text,data);return consequence(dict(steps=[step]),seen_in(view),view,words)

class Words(unittest.TestCase):
    def test_a_slider_reads_the_way_a_person_would_say_it(self):
        for raw,said in (('"5.013970866602422" [0..100]','"5" [0..100]'),('"4.207049802536481" [0..100]','"4" [0..100]'),('"0.4987" [0..1]','"0.5" [0..1]'),('"7.26" [0..10]','"7.3" [0..10]'),('"40" [0..100]','"40" [0..100]')):
            self.assertIn(said,cu3.translate('e6 Slider "Volume" = '+raw))
    def test_lines_read_as_flicks_own_engine_writes_them(self):
        for theirs,ours in (('e1 Text "3 items"','e70001 StaticText = "3 items"'),
                            ('e2 Text "Status" = "Idle"','e70002 StaticText "Status" = "Idle"'),
                            ('e3 CheckBox "I agree" on *focused','e70003 CheckBox "I agree" = "1" *focused'),
                            ('e4 RadioButton "Timers" off','e70004 RadioButton "Timers" = "0"'),
                            ('e4 Switch off (disabled)','e70004 Switch = "0" (disabled)'),
                            ('e5 Button "Turn on"','e70005 Button "Turn on"'),
                            ('e6 CheckBox "Lights on"','e70006 CheckBox "Lights on"'),
                            ('~ e7 TextField "Name" = "Ada"','~ e70007 TextField "Name" = "Ada"'),
                            ('- Text "old"','- StaticText = "old"'),
                            ('e12 Row[r3] "a | b" *selected','e70012 Row[r3] "a | b" *selected'),
                            ('# part of this window has no elements (a canvas or picture?) within [334,0] to [668,276]: a screenshot shows it','# part of this window has no elements (a canvas or picture?): a screenshot shows it'),
                            ('# columns: c1 Name','# columns: c1 Name (name a row by its first column only, also one that is not listed)')):self.assertEqual(cu3.translate(theirs),ours)
    def test_a_text_that_looks_like_a_mark_is_only_text(self):
        view=cu3.translate('# window "A"\ne1 TextArea "Body" = "x *focused # sheet"\ne2 TextField "Name" *focused',dict(focused='e2',elements=[]))
        self.assertIn('# focus: e70002 TextField "Name"\n# window "A"',view);self.assertNotIn('sheet open',view)
    def test_ids_of_the_two_engines_never_meet(self):
        self.assertEqual(cu3.inward('e70012'),'e12');self.assertEqual(cu3.inward('e70012c2'),'e12c2')
        self.assertIsNone(cu3.inward('e12'));self.assertIsNone(cu3.inward('e12c2'));self.assertEqual(cu3.inward('Save'),'Save')

class Confirmations(unittest.TestCase):
    """The cases of foreground_test, as cu-core 3 prints them."""
    def test_named_buttons_menus_and_keys(self):
        plain='# window "Notes"\ne1 Button "Delete Draft one"\ne2 Text "Delete history"\ne3 Button "Close"\ne4 Button "Don’t Save"\ne5 PopUpButton "Action" = "None"'
        for step in (dict(click='e70001'),dict(double_click='e70001'),dict(click='e70004'),dict(click='Send'),dict(click='Draft one'),dict(menu='Mailbox > Empty Trash'),dict(menu='File > Move to Bin'),
                     dict(key='cmd+delete'),dict(key='cmd+return'),dict(set='e70005',value='Delete'),dict(set='Action',value='Send')):self.assertTrue(asks(plain,step),step)
        for step in (dict(click='e70002'),dict(click='e70003'),dict(menu='File > Close'),dict(key='return'),dict(key='cmd+w'),dict(type='Send it'),dict(right_click='e70001'),dict(set='e70005',value='Archive')):
            self.assertIsNone(asks(plain,step),step)
    def test_return_in_a_sheet_and_in_a_message(self):
        sheet='# window "Notes"\n# sheet "alert" (answer it first)\ne1 Text "“plan.txt” already exists. Do you want to replace it?"\ne2 Button "Cancel"\ne3 Button "Replace"'
        self.assertTrue(cu3.translate(sheet).startswith('# window "Notes" has a sheet open (answer it first'))
        for step in (dict(click='e70003'),dict(click='Replace'),dict(key='return')):self.assertIn('already exists',asks(sheet,step) or '',step)
        self.assertIsNone(asks(sheet,dict(click='e70002')))
        alert='# window "" (modal: answer it first)\ne1 Text "Permanently delete “a”?"\ne2 Button "OK"'
        for step in (dict(click='OK'),dict(key='enter')):self.assertIn('ermanently delete',asks(alert,step) or '',step)
        box='# window "Chat"\ne7 TextArea "Message Ana" = "hi" *focused'
        self.assertEqual(asks(box,dict(key='return'),dict(focused='e7',elements=[])),'Press Return to send')
        self.assertIsNone(asks('# window "Form"\ne7 TextField "Name" *focused',dict(key='cmd+delete'),dict(focused='e7',elements=[])))
    def test_a_dialog_only_the_data_mentions_still_counts(self):
        self.assertTrue(asks('# window "Files"\ne1 Button "Erase"',dict(key='return'),dict(window=dict(title='Files',modal=True,sheet=False),elements=[])))
    def test_focus_outside_the_listed_lines_still_counts(self):
        self.assertTrue(asks('# window "Chat"\ne1 Button "Close"',dict(key='return'),dict(focused='e9',elements=[dict(id='e9',role='TextArea',label='Reply "now"')])))
    def test_what_the_engine_stops_before(self):
        def stops(label,guard=STOP):return bool(re.search(guard,label,re.I))
        for label in ('Delete','Don’t Save','Send','Yes, delete','Move to Trash','Confirm and Pay','Empty Bin…','Squash and merge'):self.assertTrue(stops(label),label)
        for label in ('Close','Order history','Sent','Undelete','Reset Zoom','Archive'):self.assertFalse(stops(label),label)
        self.assertEqual(cu3.guard_for(STOP,'Replace: “a” exists',[dict(click='x')]),dict(stop_before=STOP,allow=['Replace']))
        self.assertEqual(cu3.guard_for(STOP,'Delete',[dict(click='x'),dict(click='y')]),dict(stop_before=STOP))
        self.assertEqual(cu3.guard_for(STOP,'Press Return to send',[dict(key='return')]),{})
        self.assertEqual(cu3.guard_for(STOP,'Press Return to send',[dict(type='hello\n')]),{})
        # A yes to one line end is not a yes to what a second one, or a tab, would press.
        for more in ('a\nb\n','a\tb\n'):self.assertIn('stop_before',cu3.guard_for(STOP,'Press Return to send',[dict(type=more)]),more)

class Standin:
    """An engine that answers over a socket as cu-core 3 does. `screen` is what it shows; `act` decides how an act ends."""
    def __init__(self,folder,screen,act=None):
        self.path=os.path.join(folder,'s');self.screen=screen;self.act=act;self.calls=[];self.cancelled=threading.Event()
        self.server=socket.socket(socket.AF_UNIX);self.server.bind(self.path);self.server.listen(1)
        threading.Thread(target=self.serve,daemon=True).start()
    def serve(self):
        link,_=self.server.accept()
        def reply(q):
            if q['method']=='initialize':result={}
            else:
                name,args,meta=(q['params'][k] for k in ('name','arguments','_meta'));self.calls.append((name,args,meta['cu']))
                text,data,bad=self.act(self,args,meta['cu']) if name=='act' and self.act else (self.screen if name!='act' else 'did: it',{},False)
                if name=='act' and 'act' not in data:data=dict(data,act=dict(ran=len(args['steps']),of=len(args['steps'])))
                result=dict(content=[dict(type='text',text=text)],isError=bad,structuredContent=data)
            link.sendall((json.dumps(dict(jsonrpc='2.0',id=q['id'],result=result))+'\n').encode())
        for line in link.makefile('r'):
            q=json.loads(line)
            if q.get('method')=='notifications/cancelled':self.cancelled.set()
            else:threading.Thread(target=reply,args=(q,),daemon=True).start()
    def acts(self):return [a['steps'] for n,a,_ in self.calls if n=='act']

class Batches(unittest.TestCase):
    SCREEN='A pid=1\n# window "A"\ne1 Button "Next"\ne2 Button "Delete Everything"\ne3 Text "hi"'
    def run_steps(self,steps,act=None,yes=None,held=lambda:False,name='act',windows=None,**args):
        with tempfile.TemporaryDirectory(dir='/tmp') as folder:
            there=Standin(folder,self.SCREEN,act);engine=cu3.Engine('/none');engine.attach(dial(there.path));self.assertTrue(engine.ready())
            request=dict(id=5,method='tools/call',params=dict(name=name,arguments=dict(app='A',**(dict(steps=steps) if steps else {}),**args)))
            reply=cu3.behind(request,engine,{} if windows is None else windows,window_titles,window_change,STOP,held,yes);engine.close()
        self.assertEqual(reply['id'],5);return there,reply['result'],reply['result']['content'][0]['text']
    def test_a_batch_goes_in_one_call_with_the_stop(self):
        there,result,text=self.run_steps([dict(click='e70001'),dict(set='Name',value='e5'),dict(selectRow='e70003')])
        self.assertEqual(there.acts(),[[dict(click='e1'),dict(set='Name',value='e5'),dict(click='e3')]])
        self.assertEqual(next(m for n,_,m in there.calls if n=='act')['stop_before'],STOP)
        self.assertFalse(result['isError']);self.assertIn('e70001 Button "Next"',text)
    def test_an_old_id_presses_nothing(self):
        there,result,text=self.run_steps([dict(click='e1')]);self.assertEqual(there.acts(),[]);self.assertIn('0 of 1 steps ran. Step 1 could not run: unknown id',text);self.assertIn('e70001 Button',text)
        for step in (dict(set='e2',value=1),dict(drag='e70001',to='e2'),dict(type='x',into='e2'),dict(select='e2'),dict(click=[4,5]),dict(focus=True),dict(app='Mail')):
            there,_,text=self.run_steps([dict(click='e70001'),step]);self.assertEqual(there.acts(),[[dict(click='e1')]],step);self.assertIn('1 of 2 steps ran. Step 2 could not run',text)
    def test_a_stop_is_asked_about_and_a_yes_covers_only_that(self):
        def act(there,args,meta):return 'step 2 (click "Everything") failed: not pressed: "Delete Everything" needs the user\'s yes first\n',dict(act=dict(ran=1,of=2),needs_yes=dict(step=2,label='Delete Everything')),True
        steps=[dict(click='e70001'),dict(select='Everything')]
        _,result,text=self.run_steps(steps,act);self.assertIn('1 of 2 steps ran. Step 2 could not run: "Delete Everything" needs the user',text)
        desk=foreground.Desktop.__new__(foreground.Desktop);desk.seen={};desk.hold(result['_meta']['flick']['held'])
        self.assertEqual(consequence(dict(steps=[steps[1]]),desk.seen,''),'Delete Everything')
        self.assertIsNone(consequence(dict(steps=[steps[0]]),desk.seen,''))
        there,_,_=self.run_steps([steps[1]],yes='Delete Everything');meta=next(m for n,_,m in there.calls if n=='act')
        self.assertEqual((meta['stop_before'],meta['allow']),(STOP,['Delete Everything']))
    def test_a_yes_to_a_name_with_a_colon_in_it_counts(self):
        there,_,_=self.run_steps([dict(click='Delete Ella: swimming gala')],yes='Delete Ella: swimming gala')
        self.assertIn('Delete Ella: swimming gala',next(m for n,_,m in there.calls if n=='act')['allow'])
    def test_down_is_down(self):
        """The live lane says 300 for down. The engine's wheel says -30."""
        import live
        steps=[live.command(dict(verb='scroll',on='e70003',text=t))[1] for t in ('300','-4','')]
        self.assertEqual([a[0]['dy'] for a in (self.run_steps([s])[0].acts()[0] for s in steps)],[-30,1,-50])
        self.assertEqual(self.run_steps([dict(scroll='e70003',dy=-10)])[0].acts(),[[dict(scroll='e3',dy=-10)]]) # the careful lane is told the engine's own way
    def test_the_user_speaking_stops_it_between_steps(self):
        def act(there,args,meta):
            self.assertTrue(there.cancelled.wait(3));return 'step 3 (click "C") failed: stopped\n',dict(act=dict(ran=2,of=3)),True
        began=time.monotonic();_,result,text=self.run_steps([dict(click=c) for c in 'ABC'],act,held=lambda:time.monotonic()-began>.2)
        self.assertRegex(text,r'^2 of 3 steps ran, then the user started speaking');self.assertFalse(result['isError'])
    def test_a_step_that_may_have_partly_run_is_never_called_harmless(self):
        for why in ('the app did not select it','stopped after the last 3 of 9 places; read the text before going on'):
            _,result,text=self.run_steps([dict(click='A')],lambda *_:(f'step 1 (type "unknown id") failed: {why}\n',dict(act=dict(ran=0,of=1)),True))
            self.assertTrue(result['isError'],why);self.assertNotIn('no effect',text);self.assertIn('Fresh state',text)
        _,_,text=self.run_steps([dict(click='A',times=3)],lambda *_:('step 1 (click A x3) failed: nothing labelled "A"\n',dict(act=dict(ran=0,of=1)),True));self.assertNotIn('no effect',text)
        _,result,text=self.run_steps([dict(click='A')],lambda *_:('step 1 (click "A") failed: nothing labelled "A"\n',dict(act=dict(ran=0,of=1)),True));self.assertIn('It had no effect',text);self.assertFalse(result['isError'])
    def test_a_yes_to_a_menu_item_opens_the_menu_again(self):
        """The menu closed when the engine stopped to ask."""
        def act(there,args,meta):
            if meta['stop_before']==STOP and 'allow' not in meta:return 'step 2 (click "Delete") failed: not pressed\n',dict(act=dict(ran=1,of=2),menu_open=True,needs_yes=dict(step=2,label='Delete')),True
            return 'did: it',{},False
        with tempfile.TemporaryDirectory(dir='/tmp') as folder:
            there=Standin(folder,self.SCREEN,act);engine=cu3.Engine('/none');engine.attach(dial(there.path))
            def go(steps,yes=None):return cu3.behind(dict(id=5,params=dict(name='act',arguments=dict(app='A',steps=steps))),engine,{},window_titles,window_change,STOP,yes=yes)['result']
            go([dict(right_click='e70003'),dict(click='Delete')]);done=go([dict(click='Delete')],'Delete');go([dict(click='Delete')],'Delete');engine.close()
        guard=[m for n,_,m in there.calls if n=='act'][1]['stop_before'];self.assertFalse(re.search(guard,'Delete',re.I));self.assertTrue(re.search(guard,'Delete All',re.I))
        self.assertFalse(done['isError']);self.assertEqual(there.acts()[1:],[[dict(right_click='e3'),dict(click='Delete')],[dict(click='Delete')]])
    def test_an_app_that_never_answers_does_not_hold_up_flick(self):
        with tempfile.TemporaryDirectory(dir='/tmp') as folder:
            there=Standin(folder,self.SCREEN,lambda *_:time.sleep(5) or ('',{},False));engine=cu3.Engine('/none');engine.attach(dial(there.path));began=time.monotonic()
            result,ended=engine.call('act',dict(app='A',steps=[]),limit=-2.7)
        self.assertLess(time.monotonic()-began,2);self.assertTrue(result['isError']);self.assertEqual(ended,'late');self.assertFalse(engine.broken)
    def test_presses_are_never_hidden_in_one_step(self):
        for key in ('tab return','down space','a\nreturn','tab\n'):
            there,_,text=self.run_steps([dict(key=key)]);self.assertEqual(there.acts(),[],key);self.assertIn('step of its own',text)
        there,_,_=self.run_steps([dict(key='return',times=2)]);self.assertEqual(there.acts(),[])
        there,_,_=self.run_steps([dict(drag='e70002',to='e70002')]);self.assertEqual(there.acts(),[])
        there,_,_=self.run_steps([dict(key='\n')]);self.assertEqual(there.acts(),[[dict(key='return')]])
        there,_,_=self.run_steps([dict(key='down',times=3),dict(key='cmd+a delete')]);self.assertEqual(there.acts(),[[dict(key='down',times=3),dict(key='cmd+a delete')]])
        # Three clicks are three presses, each stopped by itself.
        def act(there,args,meta):return 'step 3 (click) failed: not pressed\n',dict(act=dict(ran=2,of=4),needs_yes=dict(step=3,label='Delete')),True
        there,result,text=self.run_steps([dict(click='e70001',times=2),dict(click='e70002'),dict(click='Next')],act)
        self.assertEqual(there.acts(),[[dict(click='e1')]*2+[dict(click='e2'),dict(click='Next')]]);self.assertTrue(text.startswith('1 of 3 steps ran. Step 2'));self.assertEqual(result['_meta']['flick']['held']['step'],dict(click='e70002'))
    def test_a_row_out_of_view_goes_by_its_first_column(self):
        there,_,_=self.run_steps([dict(click='Item 640 | 4473')]);self.assertEqual(there.acts(),[[dict(click='Item 640')]])
    def test_a_menu_that_was_opened_is_shown_and_judged(self):
        _,_,text=self.run_steps([dict(right_click='e70003')],lambda *_:('did: right-click\n+ e8 MenuItem "Archive"\n+ e9 MenuItem "Delete"',{},False))
        self.assertIn('# open menu (choose from it or press escape before using the window)\ne70008 MenuItem "Archive"\ne70009 MenuItem "Delete"\n# window "A"',text)
        self.assertEqual(consequence(dict(steps=[dict(click='e70009')]),seen_in(text),text),'Delete')
    def test_windows_that_close_are_told(self):
        _,_,text=self.run_steps([dict(key='cmd+w')],windows={('A','titles'):['B','A']});self.assertIn('# change since the last read: 1 window closed: "B"',text)
    def test_an_engine_that_goes_away_is_an_error_and_is_not_used_again(self):
        engine=cu3.Engine('/none');self.assertFalse(engine.ready())
        a,b=socket.socketpair();engine.link=a;engine.lines=a.makefile('r');b.close()
        result,_=engine.call('act',dict(app='A',steps=[dict(click='A')]));self.assertTrue(result['isError']);self.assertFalse(engine.ready())

class InFront(unittest.TestCase):
    """The same engine, in the window the user is looking at."""
    SCREEN=Batches.SCREEN
    def go(self,steps,act=None,tokens=None,yes=None,held=lambda:False):
        from unittest.mock import patch
        drawn=[]
        def draw(q):drawn.append(q['params']['arguments']['steps']);return dict(result=dict(content=[dict(type='text',text='# drawn: the picture changed along this drag')]))
        with tempfile.TemporaryDirectory(dir='/tmp') as folder, patch('foreground.guard',side_effect=tokens or (lambda *_:'1/20')):
            there=Standin(folder,self.SCREEN,act);engine=cu3.Engine('/none');engine.attach(dial(there.path))
            class New:
                def look(self,q):return cu3.behind(q,engine,{},window_titles,window_change,STOP,front=True)
                def act(self,app,steps,yes):return cu3.perform(engine,app,steps,STOP,held,yes,front=True)
            request=dict(id=7,method='tools/call',params=dict(name='act',arguments=dict(app='A',steps=steps),**(dict(_meta=dict(flick=dict(yes=yes))) if yes else {})))
            reply=foreground.dispatch(request,draw,windows={},held=held,new=New());engine.close()
        return there,drawn,reply['result'],'\n'.join(i.get('text','') for i in reply['result']['content'])
    def test_a_batch_goes_in_one_call_and_spots_are_allowed(self):
        there,drawn,result,text=self.go([dict(click='e70001'),dict(click=[40,50]),dict(type='x')])
        self.assertEqual(there.acts(),[[dict(click='e1'),dict(click=[40,50]),dict(type='x')]]);self.assertEqual(drawn,[])
        self.assertTrue(all(m.get('front') for n,_,m in there.calls if n in ('act','state')));self.assertIn('e70001 Button "Next"',text);self.assertFalse(result.get('isError'))
    def test_strokes_are_drawn_between_the_other_steps(self):
        path=dict(drag=[[1,2],[3,4]]);there,drawn,_,text=self.go([dict(click='e70001'),path,dict(click='e70001'),path])
        self.assertEqual(there.acts(),[[dict(click='e1')]]*2);self.assertEqual(drawn,[[path]]*2);self.assertIn('# drawn: the picture changed along 2 drags',text)
    def test_what_follows_a_closed_window_does_not_run_in_the_next(self):
        for step in (dict(key='cmd+w'),dict(menu='File > Close Window'),dict(click='Close')):
            tokens=iter(['1/20','1/20'][:1]+['1/21']*9);there,_,_,text=self.go([step,dict(type='x')],tokens=lambda *_:next(tokens))
            self.assertEqual(there.acts(),[[step]],step);self.assertIn('1 of 2 steps ran, then the window changed',text)
        self.assertFalse(cu3.closes(dict(click='Disclose')));self.assertFalse(cu3.closes(dict(menu='File > Save')))
    def test_another_app_coming_forward_ends_it(self):
        there,_,result,text=self.go([dict(click='A'),dict(click='B')],lambda *_:('step 2 (click "B") failed: the app is not in front any more\n',dict(act=dict(ran=1,of=2)),True),tokens=(lambda q=iter(['1/20']+[None]*9):lambda *_:next(q))())
        self.assertTrue(result['isError']);self.assertIn('before step 2',text)
    def test_a_stop_comes_back_as_a_question(self):
        there,_,result,text=self.go([dict(click='A'),dict(click='Everything')],lambda *_:('step 2 failed: not pressed\n',dict(act=dict(ran=1,of=2),needs_yes=dict(step=2,label='Delete Everything')),True))
        self.assertEqual(result['_meta']['flick']['held'],dict(step=dict(click='Everything'),label='Delete Everything'));self.assertIn('1 of 2 steps ran. Step 2 could not run',text)
        there,_,_,_=self.go([dict(click='Everything')],yes='Delete Everything');self.assertEqual(next(m for n,_,m in there.calls if n=='act')['allow'],['Delete Everything'])
    def test_an_opened_menu_is_shown(self):
        _,_,_,text=self.go([dict(right_click='e70003')],lambda *_:('did: right-click\n+ e9 MenuItem "Delete"',{},False));self.assertIn('press escape before using the window)\ne70009 MenuItem "Delete"',text)
    def test_flicks_own_questions_use_its_ids(self):
        with tempfile.TemporaryDirectory(dir='/tmp') as folder:
            there=Standin(folder,'app: A\ncontrol: e2 Text "hi" (disabled)\nbeside it: e5');engine=cu3.Engine('/none');engine.attach(dial(there.path))
            self.assertEqual(cu3.ask_flick(engine,'point',dict(x=1,y=2)),'app: A\ncontrol: e70002 StaticText = "hi" (disabled)\nbeside it: e5')
            cu3.ask_flick(engine,'where',dict(app='A',id='e70002'));self.assertEqual(there.calls[-1][1]['id'],'e2');self.assertEqual(cu3.ask_flick(engine,'where',dict(app='A',id='e2')),'');engine.close()

if __name__=='__main__':unittest.main()
