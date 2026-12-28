import unittest
from unittest.mock import Mock, patch
import foreground
from foreground import dispatch

def request(name,**args):
    return dict(id=3,method="tools/call",params=dict(name=name,arguments=dict(app="Clock",**args)))

class FocusTests(unittest.TestCase):
    @patch("foreground.guard",return_value="1/20")
    def test_move_between_steps_leaves_the_second_unsent(self,guard):
        dispatch(self.action,self.call,held=lambda:True)
        actions=[c.args[0]["params"]["arguments"]["steps"] for c in self.call.call_args_list if c.args[0]["params"]["name"]=="act"]
        self.assertEqual(actions,[[{"wait":50}]])
    def test_a_page_is_read_again_until_it_says_what_is_on_it(self):
        import foreground
        frame='e1 Button "Back"\ne2 Button "Reload"\n';blank=frame+foreground.BLANK+' (a canvas or picture?)';page=frame+'e6 WebArea "Mail"\ne7 Button "Settings"'
        reads=iter([frame,page]);self.assertEqual(foreground.filled(blank,lambda:next(reads)),page)
        self.assertEqual(foreground.filled(blank,lambda:frame,patience=.2),blank)      # a drawing stays one
        self.assertEqual(foreground.filled(page,lambda:self.fail('read twice')),page)
    def test_background_handoff(self):
        from foreground import background_target
        scope=background_target(dict(focus="Safari"),"")
        self.assertEqual(scope["allowedApps"],["safari"])
        self.assertFalse(scope["focus"] or scope["canDraw"] or scope["points"])
        self.assertEqual(background_target(dict(targetNames=["Safari"],allowedApps=["safari"]),"Mail")["targetNames"],["Safari"])
        self.assertIsNone(background_target({},"front"))
        self.assertIsNone(background_target(dict(targetNames=["Inbox","Safari"]),"Inbox"))
        dispatch(request("screenshot"),self.call,background=True)
        self.call.assert_not_called()
    def setUp(self):
        self.call=Mock(return_value=dict(result=dict(content=[])))
        self.action=request("act",steps=[{"wait":50},{"click":"Start"}])
    @patch("foreground.guard",side_effect=["1/20",None,None])
    def test_focus_loss(self,guard):
        self.assertTrue(dispatch(self.action,self.call)["result"]["isError"])
        self.assertEqual(self.call.call_count,1)
        self.assertEqual(self.call.call_args.args[0]["params"]["arguments"]["steps"],[{"wait":50}])
    @patch("foreground.guard",side_effect=["1/20","1/20",None,None])
    def test_window_changed_since_read(self,guard):
        windows={}
        dispatch(request("state"),self.call,windows=windows)
        self.assertTrue(dispatch(self.action,self.call,windows=windows)["result"]["isError"])
        self.assertEqual(guard.call_args_list[2].args,("Clock","1/20"))
        self.assertEqual(self.call.call_count,1)
    @patch("foreground.guard",return_value=None)
    def test_exception_does_not_carry_over(self,guard):
        dispatch(self.action,self.call,background=True)
        guard.assert_not_called()
        before=self.call.call_count
        self.assertTrue(dispatch(self.action,self.call)["result"]["isError"])
        self.assertEqual(self.call.call_count,before)

    def behind(self,steps,titles=("A",),after=("A",),fail=""):
        """An app behind the user's. `after` is its windows once a step has run."""
        acts=[]
        def call(q):
            a=q["params"]["arguments"]
            if q["params"]["name"]=="act":
                acts.append(a["steps"][0]);return dict(result=dict(isError=bool(fail),content=[dict(type="text",text=fail or "did")]))
            now=after if acts else titles
            return dict(result=dict(content=[dict(type="text",text="\n".join(f'# window "{t}"' for t in now))]))
        with patch("foreground.guard") as guard:
            reply=dispatch(request("act",steps=steps),call,background=True,windows={})
            guard.assert_not_called()
        return acts,reply["result"]["content"][0]["text"]
    def test_background_never_uses_screen_points_or_takes_the_front(self):
        for step in ({"click":[10,20]},{"focus":True}):
            acts,text=self.behind([{"click":"e1"},step]);self.assertEqual(acts,[{"click":"e1"}]);self.assertIn("could not run",text)
    def test_background_stops_when_its_window_changes(self):
        acts,text=self.behind([{"key":"cmd+w"},{"type":"x"}],titles=("A","B"),after=("B",))
        self.assertEqual(len(acts),1);self.assertIn("1 of 2 steps ran, then the window changed",text);self.assertIn("1 window closed",text)
    def test_background_reports_a_step_that_had_no_effect(self):
        self.assertIn("It had no effect",self.behind([{"click":"e9"}],fail="step 1 failed: unknown id e9")[1])

    @patch("foreground.guard",return_value="1/20")
    def test_a_drag_reports_what_it_drew_and_a_blank_one_stops_the_batch(self,guard):
        def run(*drawn):
            replies=iter(drawn)
            def call(q):
                text='# window "Board"' if q["params"]["name"]=="state" else "did: drag\n(no visible change)\n# drawn: "+next(replies)
                return dict(result=dict(content=[dict(type="text",text=text)]))
            return dispatch(request("act",steps=[dict(drag=[[1,1],[9,9]])]*len(drawn)),call,windows={})["result"]["content"][0]["text"]
        ink="the picture changed along this drag"
        self.assertEqual(run(ink,ink),'# drawn: the picture changed along 2 drags\nFresh state:\n# window "Board"')
        blank=run(ink,"nothing appeared along this drag.",ink)
        self.assertTrue(blank.startswith("2 of 3 steps ran, then a drag drew nothing."));self.assertNotIn("no visible change",blank)

    def desk(self,*fronts,errors={}):
        """An app whose front window follows the number of mutating steps run."""
        ran=[]
        def call(q):
            p=q['params']
            for step in p['arguments'].get('steps',[]):
                if len(ran) in errors:return dict(result=dict(isError=True,content=[dict(type='text',text=errors[len(ran)])]))
                ran.append(step)
            return dict(result=dict(content=[dict(type='text',text='window '+str(fronts[len(ran)]))]))
        def guard(app,expected='-'):
            now=fronts[len(ran)]
            if expected=='now':return now
            if not now or now.endswith('none'):return None
            return now if expected in ('-',now) else None
        patcher=patch('foreground.guard',side_effect=guard)
        patcher.start();self.addCleanup(patcher.stop)
        return call,ran

    def outcome(self,result):
        return bool(result['result'].get('isError')),result['result']['content'][0]['text']

    def test_an_action_may_change_its_own_window(self):
        for after in ('1/21','1/none'):
            call,ran=self.desk('1/20',after)
            windows={}
            failed,text=self.outcome(dispatch(request('act',steps=[dict(click='x')]),call,windows=windows))
            self.assertFalse(failed)
            self.assertEqual(text,'window '+after)
            self.assertEqual(windows['Clock'],after)

    def test_get_rid_of_that_shuts_the_window_and_get_rid_of_a_thing_does_not(self):
        shuts=lambda words:foreground.ending(dict(click='e1'),{'e1':('Button','Close window')},words,'e1 Button "Close window"')
        for words in ('ugh get rid of that','get rid of this please','dismiss it','kill that window','make it go away','close it'):self.assertIsNone(shuts(words),words)
        for words in ("don't get rid of that",'dont dismiss it','get rid of that box','get rid of the advert','dismiss this message','get rid of it in the letter','what is this','kill that process'):self.assertTrue(foreground.closing(shuts(words)),words)
    def test_an_advert_may_be_skipped_and_a_step_may_not(self):
        go=lambda view:foreground.ending(dict(click='e1'),{'e1':('Button','Skip')},'find where he ties the knot',view)
        self.assertIsNone(go('e1 Button "Skip"\ne2 Group "Sponsored"'));self.assertEqual(go('e1 Button "Skip"\ne2 Heading "Add a passkey"'),'Skip')
    def test_a_link_to_the_booking_page_is_only_the_way_in(self):
        go=lambda role,view:foreground.ending(dict(click='e1'),{'e1':(role,'BOOK NOW')},'book me a balloon ride','e1 '+role+' "BOOK NOW"\n'+view)
        self.assertIsNone(go('Link','e2 TextField "Address and search bar" = "balloon.example"'));self.assertEqual(go('Button',''),'BOOK NOW');self.assertEqual(go('Link','e2 TextField "Full name" = "Sam Lee"'),'BOOK NOW')
    def test_shutting_is_read_with_its_whole_clause(self):
        for words,want in (('get rid of that',True),("I really don't want you to get rid of that",False),("I don't need this, get rid of it",True)):self.assertEqual(foreground.shutting(words),want,words)
        view='# window "Home"\n# other windows (1): "New York Times"\ne5 Button "Open New York Times"'
        self.assertTrue(foreground.already_open(dict(click='e5'),view,'open new york times'));self.assertIsNone(foreground.already_open(dict(click='e5'),view,'open a new window of new york times'))
    def test_a_window_that_is_open_comes_forward_instead_of_opening_twice(self):
        view='Folio pid=1 front\n# other windows ALREADY OPEN (switch with {menu:"Window > title"}, do not open another copy; state all:true reads them): "Meadow", "Plan", "Plan"\n# window "Index"\ne13 Button "Open Meadow"\ne14 Button "Open Harbour"\ne15 Button "Delete Meadow"\ne16 Button "Open Plan"'
        go=lambda aim,words='get meadw up for me':foreground.already_open(dict(click=aim),view,words)
        self.assertEqual(go('e13'),dict(menu='Window > Meadow'))
        for aim in ('e14','e15','e16'):self.assertIsNone(go(aim),aim)
        self.assertIsNone(go('e13','open a second meadow window'));self.assertIsNone(foreground.already_open(dict(menu='File > Open'),view,'open meadow'))
    def test_closing_one_of_two_identical_windows_is_reported(self):
        from foreground import window_change,window_titles
        before=window_titles('# other windows ALREADY OPEN (x): "Same", "Index"\n# window "Same"\ne1 Button "A"')
        self.assertEqual(sorted(before),['Index','Same','Same'])
        text=window_change(['Same','Same','Index'],['Same','Index'],True)
        self.assertIn('1 window closed: "Same"',text)
        self.assertIn('"Same", which was already open behind it, is now in front',text)
        self.assertEqual(window_change(['A'],['B'],False),'')
        self.assertIn('1 window opened: "B"',window_change(['A'],['B','A'],True))
        self.assertIn('no windows remain',window_change(['A'],[],True))

    def test_batch_pauses_at_a_new_window_without_running_the_rest(self):
        call,ran=self.desk('1/20','1/21','1/21')
        windows={}
        failed,text=self.outcome(dispatch(self.action,call,windows=windows))
        self.assertFalse(failed)
        self.assertEqual(ran,[{'wait':50}])
        self.assertIn('1 of 2 steps ran',text)
        self.assertIn('window 1/21',text)
        self.assertFalse(self.outcome(dispatch(request('act',steps=[dict(click='y')]),call,windows=windows))[0])

    def test_another_app_in_front_is_never_operated(self):
        call,ran=self.desk('1/20',None)
        failed,text=self.outcome(dispatch(request('act',steps=[dict(click='link')]),call))
        self.assertFalse(failed)
        self.assertIn('unconfirmed',text)
        self.assertTrue(self.outcome(dispatch(self.action,call))[0])
        self.assertEqual(len(ran),1)

    def test_steps_rejected_before_running_return_state_but_unknown_effects_stop(self):
        for reason,stops in [('step 1 failed: unknown id e4: call state again\ndid: nothing',False),
                             ('step 1 failed: menu item did not press (-25204)',True)]:
            call,ran=self.desk('1/20','1/20',errors={1:reason})
            failed,text=self.outcome(dispatch(self.action,call))
            self.assertEqual(failed,stops)
            if not stops:self.assertIn('window 1/20',text)

    @patch("foreground.guard",return_value="1/20")
    def test_select_visible_label_via_fresh_cell(self,guard):
        def reply(text):
            return dict(result=dict(content=[dict(type='text',text=text)]))
        self.call.side_effect=[reply('e9 Cell[r2,c1] *focused\ne11 StaticText[r2,c1] = "Report"'),reply('clicked'),reply('Report selected')]
        result=dispatch(request('act',steps=[dict(selectRow='e11')]),self.call)
        self.assertEqual(self.call.call_args_list[1].args[0]['params']['arguments']['steps'],[{'click':'e9'}])
        self.assertEqual(result['result']['content'][0]['text'],'Report selected')

    def test_preparation_cannot_type_or_confirm(self):
        from foreground import preparation_allowed,row_cells
        for step in [{'click':'Delete'},{'key':'return'},{'type':'yes'},{'selectRow':'e1','click':'Confirm'}]:
            self.assertFalse(preparation_allowed('act',dict(steps=[step])))
        self.assertTrue(preparation_allowed('act',dict(steps=[dict(selectRow='e12')])))
        self.assertEqual(row_cells('e1 Cell[r1,c1]\ne2 CheckBox[r1,c1]\ne3 StaticText[r1,c1] = "Keep"'),{})

    @patch("foreground.guard",return_value="1/20")
    def test_action_uses_actual_window_state_not_dispatch_message(self,guard):
        def reply(text):
            return dict(result=dict(content=[dict(type='text',text=text)]))
        self.call.side_effect=[reply('Click sent'),reply('Still compact. View options available.')]
        result=dispatch(request('act',steps=[dict(click='Expand')]),self.call)
        self.assertEqual(self.call.call_args.args[0]['params']['name'],'state')
        self.assertEqual(result['result']['content'][0]['text'],'Still compact. View options available.')

    def test_consequential_controls_need_a_person(self):
        from foreground import consequence
        seen=dict(e1=('Button','Delete Draft one'),e2=('StaticText','Delete history'),e3=('Button','Close'),e4=('Button','Don’t Save'))
        plain='# window "Notes"\ne3 Button "Close"'
        for step in [dict(click='e1'),dict(click='e4'),dict(click='Send'),dict(menu='Mailbox > Empty Trash'),
                     dict(menu='File > Move to Bin'),dict(key='cmd+delete'),dict(key='cmd+return')]:
            self.assertTrue(consequence(dict(steps=[dict(wait=5),step]),seen,plain),step)
        for step in [dict(click='e2'),dict(click='e3'),dict(menu='File > Close'),dict(key='return'),dict(key='cmd+w'),
                     dict(type='Send it'),dict(set='e1',value='x'),dict(click=[4,5]),dict(click='Sent')]:
            self.assertIsNone(consequence(dict(steps=[step]),seen,plain),step)
        for label in ('Confirm and Pay','Complete Purchase','Confirm order','Place Bid','Schedule Send','Close Without Saving','Clear History…','Clear browsing data',
                      'Reset All Settings','Cancel subscription','Shut Down…','Restart Now','Merge pull request','Squash and merge','Revert Changes','Forget This Network…'):
            self.assertEqual(consequence(dict(steps=[dict(click=label)]),{},plain),label)
        for label in ('Clear','Reset Zoom','Quit','Order history','Restart','Merge Cells','Confirm','Schedule','Cancel','Book now','Checkout','Revoked','Leave a comment'):
            self.assertIsNone(consequence(dict(steps=[dict(click=label)]),{},plain),label)
        # The engine takes part of a name, so part of a name is judged as the control it would press.
        parts={'e1':('Button','Delete Everything'),'e2':('Button','Everything else'),'e3':('StaticText','Delete nothing'),'e4':('Button','Archive')}
        self.assertEqual(consequence(dict(steps=[dict(click='Everything')]),parts,plain),'Delete Everything')
        for label in ('Everything else','Archive','nothing','e4'):self.assertIsNone(consequence(dict(steps=[dict(click=label)]),parts,plain),label)
        self.assertTrue(consequence(dict(steps=[dict(key='return')]),seen,'# window "A" (modal: answer it first)\ne9 Button "Erase"'))
        self.assertTrue(consequence(dict(steps=[dict(key='return')]),seen,'# focus: e7 TextArea "Message Ana"'))
        self.assertIsNone(consequence(dict(steps=[dict(key='cmd+delete')]),seen,'# focus: e7 TextField "Name"'))

    def test_yes_is_judged_by_the_question_it_answers(self):
        from foreground import consequence,portion
        def ask(view,step):
            seen={m[1]:(m[2],m[3]) for m in map(__import__('foreground').CONTROL.match,view.splitlines()) if m}
            return consequence(dict(steps=[step]),seen,view)
        save='# window "Notes" has a sheet open (answer it first)\ne1 StaticText = "“plan.txt” already exists. Do you want to replace it?"\ne2 Button "Cancel"\ne3 Button "Replace"'
        for step in (dict(click='e3'),dict(click='Replace'),dict(key='return')):self.assertIn('already exists',ask(save,step) or '',step)
        self.assertIsNone(ask(save,dict(click='e2')))
        gone='# window "" (modal: answer it first)\ne1 StaticText = "Are you sure you want to permanently delete “a”?"\ne2 Button "OK"\ne3 Button "Cancel"'
        self.assertIn('permanently delete',ask(gone,dict(click='OK')))
        for text,button in (('Are you sure you want to restart your computer now?','Restart'),('Leave site? Changes you made may not be saved.','Leave'),('Your unsaved changes will be lost.','Quit'),('Clear the list? This can’t be undone.','Clear')):
            view=f'# window "" (modal: answer it first)\ne1 StaticText = "{text}"\ne2 Button "{button}"\ne3 Button "Cancel"\ne4 Button "Save"'
            self.assertTrue(ask(view,dict(click='e2')),text)
            for safe in ('e3','e4'):self.assertIsNone(ask(view,dict(click=safe)),text)
        # Harmless questions, a search box's own Replace, and a document that merely mentions it.
        for view,step in (('# window "" (modal: answer it first)\ne1 StaticText = "Update finished."\ne2 Button "OK"',dict(click='e2')),
                          ('# window "Find"\ne1 TextField "Replace with"\ne2 Button "Replace"',dict(click='e2')),
                          ('# window "Form"\ne1 StaticText = "Do you want to remove the old address?"\ne2 Button "Continue"',dict(click='e2')),
                          ('# window "" (modal: answer it first)\ne1 TextArea = "delete this?"\ne2 Button "OK"',dict(click='e2'))):
            self.assertIsNone(ask(view,step),view)
        self.assertEqual(portion([dict(key='cmd+s'),dict(click='Save'),dict(click='Replace')],lambda s:None),2)
        self.assertEqual(portion([dict(click='OK'),dict(click='Next')],lambda s:None),1)

    def test_a_reply_that_only_says_what_changed_keeps_the_rest(self):
        from foreground import Desktop,consequence
        d=Desktop.__new__(Desktop);d.seen={};d.view=''
        d.notice('# window "Files"\ne1 Button "New"\ne2 StaticText = "3 items"')
        d.notice('step 2 failed: nothing labelled "Next"\n- StaticText = "3 items"\n+ # window "" (modal: answer it first)\n+ e8 StaticText = "Permanently delete 3 items?"\n+ e9 Button "OK"')
        self.assertEqual(d.view,'# window "Files"\ne1 Button "New"\n# window "" (modal: answer it first)\ne8 StaticText = "Permanently delete 3 items?"\ne9 Button "OK"')
        for step in (dict(click='e9'),dict(click='OK'),dict(key='return')):self.assertTrue(consequence(dict(steps=[step]),d.seen,d.view),step)
        d.notice('~ e9 Button "Close"');self.assertNotIn('"OK"',d.view);self.assertEqual(d.view.count('e9 '),1)
        d.notice('Google Chrome\nFinder');self.assertIn('Permanently',d.view)
        d.notice('# window "Files"\ne1 Button "New"');self.assertNotIn('Permanently',d.view)

    def test_every_way_of_pressing_is_judged_alike(self):
        from foreground import consequence,needs_agreement
        seen=dict(e1=('Button','Delete Draft one'),e2=('PopUpButton','Action'),e3=('TextField','Subject'),e4=('MenuButton','More'))
        for step in [dict(double_click='e1'),dict(double_click='Send'),dict(set='e2',value='Delete'),dict(set='Action',value='delete'),
                     dict(set='e4',value='Move to Trash'),dict(set='Unread control',value='Send')]:
            self.assertTrue(consequence(dict(steps=[step]),seen,''),step)
        for step in [dict(right_click='e1'),dict(set='e2',value='Archive'),dict(set='e3',value='Send me the report'),dict(set='e2',value=3)]:
            self.assertIsNone(consequence(dict(steps=[step]),seen,''),step)
        for step in ({'double_click':[10,20]},{'right_click':[10,20]}):
            acts,text=self.behind([{'click':'e1'},step]);self.assertEqual(acts,[{'click':'e1'}]);self.assertIn('could not run',text)
        import tempfile
        with tempfile.TemporaryDirectory() as folder:
            flag=folder+'/flag'
            with open(flag+'.confirm','w') as f:f.write('tidy up')
            self.assertEqual(needs_agreement(dict(steps=[dict(double_click='e77')]),seen,'',flag),'unread')
            self.assertEqual(needs_agreement(dict(steps=[dict(right_click=[4,5])]),seen,'',flag),'A click on a bare screen point')

    def test_a_key_is_the_same_key_however_it_is_written(self):
        from foreground import consequence,portion,keys
        box='# focus: e7 TextArea "Message Ana"'
        for key in ('return','Enter','\n','\r','⏎','tab return'):
            self.assertEqual(consequence(dict(steps=[dict(key=key)]),{},box),'Press Return to send',key)
            self.assertEqual(portion([dict(click='Next'),dict(key=key)],lambda s:None),1,key)
        for key in ('cmd+return','command+enter','Cmd + Return','super_l+return'):self.assertEqual(consequence(dict(steps=[dict(key=key)]),{},''),'Press Command-Return',key)
        for key in ('cmd+delete','command+backspace','CMD + Delete'):self.assertEqual(consequence(dict(steps=[dict(key=key)]),{},''),'Delete the selection',key)
        self.assertEqual(consequence(dict(app='Mail',steps=[dict(key='shift+command+d')]),{},''),'Send mail')
        for key in ('cmd+a','shift+return','space','down down','cmd++'):self.assertIsNone(consequence(dict(steps=[dict(key=key)]),{},box),key)
        self.assertEqual(keys(dict(key=' ')),['space']);self.assertEqual(keys({}),[])

    def test_more_than_they_spoke_of_is_looked_at_first(self):
        from foreground import closing,ending
        look=lambda label,words,role='Button':ending(dict(click='e1'),{'e1':(role,label)},words,f'e1 {role} "{label}"')
        for label,words in (('Everything off','kitchen speaker off and the fan'),('Pause all boxes','no veg on friday'),('Email everyone','joan is coming too'),('Reset','make it a bit bigger'),('Turn off step sounds','i think i left the oven on, turn it off'),('Stop recording','stop the music')):self.assertEqual(look(label,words),label,words)
        for label,words in (('Everything off','turn everything off'),('Show all','find my letter'),('All photos','find my letter'),('Turn off step sounds','turn off the step sounds'),('Turn off notifications','stop the notification noises, turn them off'),('Open','open my letter'),('Pause','pause it')):self.assertIsNone(look(label,words),label)
        # A question is answered by looking, and a switch they never named may be a guess.
        for label,words,role in (('Put me down','am i down for the quiz, its Aiko','Button'),('Mark as taken','hav i had my white capsule','Button'),('Fish tank','turn off the porch light and the telly','Switch')):self.assertEqual(look(label,words,role),label,words)
        for label,words,role in (('Page 2','am i down for the quiz','Button'),('Show more','who is coming','Button'),('Porch light','turn off the porch light and the telly','Switch'),('Dark theme','make it dark','Switch'),('Fish tank','turn them all off','Switch'),('Add','put jam on the list','Button'),('Add to basket','can you get me the blue one','Button')):self.assertIsNone(look(label,words,role),label)
        self.assertEqual(ending(dict(set='e1',value='false'),{'e1':('Switch','Fish tank')},'the telly off'),'Fish tank')
        self.assertTrue(closing(look('close window','dont let him in')));self.assertIsNone(look('close window','close this window'));self.assertFalse(closing('Stop'))
    def test_a_typed_line_end_sends_as_return_does(self):
        from foreground import CONTROL,consequence,portion
        def ask(view,step):return consequence(dict(steps=[step]),{m[1]:(m[2],m[3]) for m in map(CONTROL.match,view.splitlines()) if m},view,'write hello to sam but dont send it')
        chat='# window "Chat"\n# focus: e1 TextArea "{}"\ne1 TextArea "{}"\ne2 Button "{}"'
        for box,button in (('Type a message','Send'),('Escribe algo','Enviar'),('Ask anything','Send'),('Nachricht','Mikrofon'),('Aa','发送')):
            view=chat.format(box,box,button)
            for step in (dict(type='hello\n'),dict(type='hello\r\nare you there'),dict(type='hello\n',into='e1'),dict(type='hello\n',into=box),dict(key='return')):self.assertEqual(ask(view,step),'Press Return to send',(box,step))
            for step in (dict(type='hello'),dict(set='e1',value='hello\nyou'),dict(key='shift+return')):self.assertIsNone(ask(view,step),(box,step))
        # A line end that only starts a new line is nobody's business: a document, a letter, a form, a search.
        for view in ('# focus: e1 TextArea "Notes"\ne1 TextArea "Notes"\ne2 Button "Share"','# focus: e1 TextArea "Post"\ne1 TextArea "Post"\ne2 Button "Publish"',
                     '# focus: e1 TextArea "Message body"\ne3 TextField "Subject"\ne1 TextArea "Message body"\ne2 Button "Send"',
                     '# focus: e1 TextArea "Your message"\ne3 TextField "Your name"\ne1 TextArea "Your message"\ne2 Button "Send"',
                     '# focus: e1 TextField "Search chats"\ne1 TextField "Search chats"\ne2 Button "Send"'):self.assertIsNone(ask(view,dict(type='one\ntwo\n')),view)
        # Nothing before it or after it goes out on the same yes.
        self.assertEqual(portion([dict(click='e1'),dict(type='hello\n'),dict(click='e3')],lambda s:None),1)
        self.assertEqual(portion([dict(type='hello\n'),dict(type='more\n')],lambda s:None),1)
        # Everything selected and a list typed over it is one go. Whatever could move the keys first, or sends, still stands apart.
        list_=dict(type='one\ntwo')
        self.assertEqual(portion([dict(key='cmd+a'),list_,dict(key='cmd+s')],lambda s:None),2)
        self.assertEqual(portion([dict(key='cmd+down'),dict(type='- '),list_],lambda s:None),3)
        self.assertEqual(portion([dict(key='cmd+a'),list_],lambda s:'\n' in s.get('type','')),1)
        for first in (dict(click='e3'),dict(key='tab'),dict(key='cmd+n'),dict(key='cmd+a tab'),dict(type='a',into='e2'),dict(key='escape'),'odd'):self.assertEqual(portion([first,list_],lambda s:None),1,first)

    def test_sending_requires_final_approval_even_when_requested(self):
        from foreground import consequence
        for said,label,stops in [('tell sam im late','Send',True),('start a thread about trains','Send',True),
                                 ('tidy this up','Send',True),('tell sam im late','Delete chat',True),('post it','Buy now',True)]:
            self.assertEqual(bool(consequence(dict(steps=[dict(click=label)]),{},'',said)),stops,(said,label))

    def test_tool_scope_replaced_between_requests(self):
        import tempfile
        from foreground import bind_targets,allowed_target
        with tempfile.TemporaryDirectory() as directory:
            flag=directory+'/mode'
            bind_targets(flag,['tempo studio','test.tempo'])
            for name in ('state','act','open','screenshot','menu'):
                self.assertFalse(allowed_target(flag,name,dict(app='Old Editor')))
                self.assertFalse(allowed_target(flag,name,{}))
                self.assertTrue(allowed_target(flag,name,dict(app='Tempo Studio')))
                self.assertTrue(allowed_target(flag,name,dict(app='test.tempo')))
            self.assertTrue(allowed_target(flag,'apps',{}))
            bind_targets(flag,['old editor'])
            self.assertFalse(allowed_target(flag,'act',dict(app='Tempo Studio')))
            bind_targets(flag,[])
            self.assertTrue(allowed_target(flag,'state',dict(app='Tempo Studio')))

    @patch('foreground.guard',side_effect=['1/7',None])
    def test_preload_discards_changed_window(self,guard):
        from foreground import observe
        self.assertEqual(observe(dict(params=dict(app='Current')),self.call,'unused'),{})
        self.assertEqual(guard.call_args_list[0].args,('Current','observe'))
        self.assertEqual(guard.call_args_list[1].args,('Current','1/7'))
        self.assertEqual(self.call.call_args.args[0]['params']['name'],'state')

    @patch('foreground.guard',return_value=None)
    def test_preload_never_activates_or_reads_background_window(self,guard):
        from foreground import observe
        self.assertEqual(observe(dict(params=dict(app='Inactive')),self.call,'unused'),{})
        self.call.assert_not_called()

    def test_preload_filters_sensitive_controls(self):
        from foreground import visible_context
        desktop=Mock()
        desktop.rpc.return_value=dict(token='1/7',text='SecureTextField')
        self.assertIsNone(visible_context(desktop,'Current'))

    def test_abandoned_read_cannot_satisfy_a_later_call(self):
        from foreground import Desktop
        import queue
        desktop=Desktop.__new__(Desktop)
        desktop.child=Mock()
        desktop.sequence=0
        desktop.replies=Mock()
        desktop.replies.get.side_effect=[queue.Empty,dict(id=1,result='old'),dict(id=2,result='fresh')]
        self.assertEqual(desktop.rpc('flick/observe',{}),{})
        self.assertEqual(desktop.rpc('tools/call',{}),'fresh')
        desktop.child.terminate.assert_not_called()

    @patch('foreground.guard',side_effect=['1/7',None])
    def test_menu_read_discarded_on_focus_loss(self,guard):
        result=dispatch(request('menu'),self.call)
        self.call.assert_called_once()
        self.assertTrue(result['result']['isError'])

    def test_timeout_does_not_replay_mutation(self):
        from foreground import Desktop
        import queue
        desktop=Desktop.__new__(Desktop);desktop.seen={}
        desktop.child=Mock()
        desktop.sequence=0
        desktop.replies=Mock()
        desktop.replies.get.side_effect=queue.Empty
        with self.assertRaises(RuntimeError):
            desktop.invoke('act',dict(app='Synthetic',steps=[dict(click='e1')]))
        desktop.child.terminate.assert_called_once()
        self.assertEqual(desktop.sequence,1)

class ScreenTests(unittest.TestCase):
    """Two Flicks, one screen."""
    def test_one_at_a_time_and_the_next_starts_by_itself(self):
        import subprocess,sys,tempfile,threading,time
        from foreground import Screen
        with tempfile.TemporaryDirectory() as folder:
            path=folder+'/screen';mine=Screen(path)
            self.assertFalse(mine.take());self.assertFalse(mine.take())
            other='import sys;sys.path.insert(0,%r);from foreground import Screen;s=Screen(%r);print("waiting",flush=True);moved=s.take(lambda:print("said",flush=True),.02);print("mine",moved,flush=True);sys.stdin.read()'%('.',path)
            p=subprocess.Popen([sys.executable,'-c',other],stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True)
            self.assertEqual([p.stdout.readline().strip() for _ in range(2)],['waiting','said'])
            mine.give();self.assertEqual(p.stdout.readline().strip(),'mine True')
            waited=[]
            t=threading.Thread(target=lambda:waited.append(mine.take(pause=.02)));t.start();time.sleep(.1);self.assertEqual(waited,[])
            # One that dies gives the screen up.
            p.kill();p.wait();t.join(3);self.assertEqual(waited,[True]);p.stdin.close();p.stdout.close()
            self.assertFalse(mine.take())
            with open(path,'w') as f:f.write('flick') # Flick itself opened an app
            self.assertTrue(mine.take());self.assertFalse(mine.take());mine.give()
    def test_background_handoff_can_leave_the_screen_queue(self):
        import tempfile
        from foreground import Screen
        with tempfile.TemporaryDirectory() as folder:
            owner=Screen(folder+'/screen');other=Screen(folder+'/screen')
            owner.take()
            try:
                self.assertIsNone(other.take(cancel=lambda:True))
                self.assertIsNone(other.file)
                self.assertTrue(owner.file)
            finally:owner.give()
    def test_a_question_gives_the_screen_up_only_if_it_stays_open(self):
        import tempfile,time
        from foreground import Screen
        with tempfile.TemporaryDirectory() as folder:
            a=Screen(folder+'/screen');a.take();a.pause(.05);a.take();time.sleep(.1);self.assertTrue(a.file)
            a.pause(.05);time.sleep(.15);self.assertIsNone(a.file);a.take();a.give()

class PointingTests(unittest.TestCase):
    def test_words_read_as_the_sentence_a_person_sees(self):
        from foreground import passages
        words='\n'.join(f'e{i} StaticText = "{w}"' for i,w in enumerate('since give for late come'.split(),20))
        text=passages('# window "P"\ne1 Button "Go"\n'+words+'\ne40 StaticText = "far" (off-screen)')
        self.assertIn('e20..e24 text run (5 parts) = "since give for late come"',text)
        self.assertIn('e1 Button "Go"',text)
        self.assertIn('e40 StaticText = "far" (off-screen)',text)
        self.assertEqual(passages('e1 StaticText = "a"\ne2 StaticText = "b"'),'e1 StaticText = "a"\ne2 StaticText = "b"')

    def test_words_already_there_are_not_written_over(self):
        from foreground import Written,keep
        w=Written();view='# window "Notes"\n# focus: e7 TextArea "Body" = "Call Dr Lee on Monday"\ne7 TextArea "Body" = "Call Dr Lee on Monday" *focused\ne3 TextField "Title" = "x"'
        over=lambda words,*steps,view=view:w.over(dict(steps=list(steps)),view,words)
        ask='write a shopping list in notes'
        self.assertEqual(over(ask,dict(set='e7',value='Milk')),'Call Dr Lee on Monday')
        self.assertEqual(over(ask,dict(set='Body',value='Milk')),'Call Dr Lee on Monday')
        self.assertTrue(over(ask,dict(key='cmd+a'),dict(type='Milk')))
        self.assertIsNone(over(ask,dict(key='cmd+a')));self.assertTrue(over(ask,dict(key='delete')))
        self.assertIsNone(over(ask,dict(key='cmd+a')));self.assertIsNone(over(ask,dict(key='cmd+c')));self.assertIsNone(over(ask,dict(type='Milk')))
        # Adding, other fields, a request to change it, and Flick's own words are all fine.
        self.assertIsNone(over(ask,dict(set='e7',value='Call Dr Lee on Monday⏎Milk')));self.assertIsNone(over(ask,dict(set='e3',value='y')))
        for yes in ('make it shorter','fix the spelling','replace that with a poem','fill in this form'):self.assertIsNone(over(yes,dict(set='e7',value='Milk')))
        w.note([dict(type='Call Dr Lee'),dict(set='e7',value='on Monday')]);self.assertIsNone(over(ask,dict(set='e7',value='Milk')))
        hint='e7 TextArea "Message Ana" = "Message Ana" *focused\ne8 TextArea "" = "Type a message"'
        self.assertIsNone(over('tell ana hi',dict(set='e7',value='hi'),view=hint));self.assertIsNone(over('tell ana hi',dict(set='e8',value='hi'),view=hint))
        self.assertIn('cmd+n',keep('x'))

    def test_here_and_there_are_several_things(self):
        from foreground import pointing
        class Desk:
            seen={}
            def rpc(self,method,args):return dict(text='') if method=='flick/selection' else dict(text=f'app: A\ncontrol: e{args["x"]} Button "Thing {args["x"]}"')
        spots=[[1,2],[5,2],[9,2]];text=pointing(Desk(),dict(points=spots,focus='A',utterance='move this in here and that there'))
        self.assertLess(text.index('Thing 1'),text.index('Thing 5'));self.assertLess(text.index('Thing 5'),text.index('Thing 9'));self.assertIn('e5',Desk.seen)
        # One “this” is about where they began and ended, and never what the pointer passed over.
        self.assertNotIn('Thing 5',pointing(Desk(),dict(points=spots,focus='A',utterance='what does this do')))
    def test_a_button_in_a_strip_is_a_choice_and_not_a_switch(self):
        from foreground import ending,one_of_a_strip
        view='e1 Toggle "Details" on\ne2 Toggle "Parts" off\ne3 Heading "Bike"\ne4 Toggle "Mute" off\ne5 Text "x"\ne6 Toggle "Bold" off\ne7 Toggle "Italic" off'
        self.assertEqual([one_of_a_strip(view,f'e{i}') for i in range(1,8)],[False,True,False,False,False,False,False])
        self.assertIsNone(ending(dict(click='e2'),{'e2':('Toggle','Parts')},'which bolt does the old bike need',view))
        self.assertEqual(ending(dict(click='e4'),{'e4':('Toggle','Mute')},'which bolt does the old bike need',view),'Mute')
    def test_pointing_names_selection_and_control(self):
        from foreground import pointing,consequence
        class Desk:
            seen={}
            def rpc(self,method,args):
                if method=='flick/selection':return dict(text='teh cat')
                return dict(text='app: A\nwindow: "W"\ncontrol: e9 Button "Delete"')
        desk=Desk()
        text=pointing(desk,dict(points=[[1,2],[1,3]],focus='A'))
        self.assertIn('teh cat',text);self.assertIn('Delete',text)
        self.assertNotIn('when it ended',text)
        # A control found by pointing is still guarded by its real label.
        self.assertEqual(consequence(dict(steps=[dict(click='e9')]),desk.seen,''),'Delete')


class Removing(unittest.TestCase):
    """The same cases as safety.rs, so the Mac and Windows agree."""
    def test_a_removal_needs_a_reason_to_skip_the_question(self):
        import foreground
        def beside(text):return f'e1 StaticText "{text}"\ne2 Button "Delete"'
        for text,words in (('Reply','write a clear reply to Sam'),('Draft','remove the typo in my draft'),('Home address','delete the old address')):
            self.assertFalse(foreground.undoable('Delete',beside(text),words,'Safari'),words)
        self.assertTrue(foreground.undoable('Delete',beside('Old address'),'delete the old address','Safari'))
        # The removal rule once took the name of the pattern that reads this.
        self.assertTrue(foreground.sending('message Sam that I am late'))
        page=beside('Old address');two=page+'\ne2 Button "Delete"';no=self.assertFalse;yes=self.assertTrue;f=foreground.undoable
        no(f('Delete',page,'check my addresses','Safari'));yes(f('Delete',page,'delete the old address','Safari'))
        no(f('Delete',two,'delete the old address','Safari'));no(f('Delete',page,"don't delete anything",'Safari'))
        yes(f('Delete the selection','','tidy this note','TextEdit'));yes(f('Delete the selection','','tidy this','Finder'))
        yes(f('Delete',page+'\ne2 Button "Undo"','tidy up','Safari'))
        no(f('Delete',page+'\ne2 StaticText "This can’t be undone."','delete the old address','Safari'))
        for label in ('Delete account','Delete all','Empty Trash','Remove member','Send','Discard','Uninstall'):no(f(label,'','delete it','TextEdit'),label)
