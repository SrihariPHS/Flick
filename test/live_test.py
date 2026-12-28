"""Pure checks for the live lane. No provider, no desktop."""
import json, sys, unittest
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import live,person
import foreground

def lane(before='',**kw):
    l=live.Live('App',before,**kw);l.begin();return l
def step(l,text='',ok=True,**kw):
    tool,args=l.next(**kw);l.record(tool,args,ok,text);return args

class OwningUp(unittest.TestCase):
    def test_a_page_that_came_up_needs_no_second_look(self):
        rows=lambda n:'\n'.join(f'e{k} Link "Thing {k}"' for k in range(20,20+n))
        def lane(words,after,address='https://maps.example/x'):
            l=live.Live('Chrome','# window "New tab"\ne1 TextField "Address"',question=live.wants_answer(words));l.typed=words;l.spoken=[words]
            l.record('open',dict(app='Chrome',path=address),True,after);l.end=('done',('Here it is.',''));return l
        up=lane('take me to the opera house','# window "Opera House - Maps"\n'+rows(30));self.assertTrue(up.page_up());self.assertFalse(up.page_coming());self.assertEqual(up.effect()[0],'verified')
        blank=lane('take me to the opera house','# window "Untitled"\ne1 TextField "Address"');self.assertTrue(blank.page_coming());self.assertIsNone(blank.effect())
        self.assertIsNone(lane('take me to the opera house','# window "404 not found"\n'+rows(30)).effect())
        self.assertIsNone(lane('book me a table at Rosa','# window "Rosa"\n'+rows(30)).effect())
        asks='# window "maps.example wants to: Know your location"\ne5 Button "Close"\ne6 Button "Allow this time"'
        self.assertEqual(lane('take me to the opera house',asks).effect()[0],'verified')
        self.assertEqual(lane('book me a table at Rosa',asks).lines[0],('step',dict(click='e5')))
    def test_the_payment_page_is_the_end(self):
        page='# window "Payment"\ne41 StaticText "Saturday, 2 adults, total $758"\ne42 TextField "Card number"\ne44 Button "Pay $758"'
        l=live.Live('Safari','# window "Rides"\ne1 Button "Continue"');l.acted=True;l.view=page
        for end,want in ((('done',('Saturday for 2, $758 in all.','')),'Saturday for 2, $758 in all.'),(('done',('Ready.','')),'Ready. It comes to $758 in all.'),(('ask','Please give me the card number and security code'),'It is all filled in. Only paying is left, and that part is yours. It comes to $758 in all.')):
            l.end=end;self.assertEqual(l.at_till(),want)
        l.end=('look','');self.assertIsNone(l.at_till());l.end=('done',('Ready.',''));l.acted=False;self.assertIsNone(l.at_till())
    def test_an_extra_that_came_ticked_comes_off_first(self):
        def runs(words,box,steps):
            view='# window "Trip"\n'+box+'\ne10 Button "Continue"\ne7 Button "More adults"'
            l=live.Live('Safari',view);l.typed=words;l.spoken=[words];l.app='Safari';l.view=l.plan_view=view;l.acted=True
            l.lines.extend(('step',s) for s in steps);return l.next()[1]['steps'][0]
        ticked='e8 CheckBox "Add flight insurance, $25 each" is ticked';go=[dict(click='e10')]
        self.assertEqual(runs('book two seats on saturday',ticked,go),dict(set='e8',value='false'))
        for words,box,steps in (('book two seats with insurance',ticked,go),('book two seats',ticked.replace('is ticked','is not ticked'),go),('book two seats','e8 CheckBox "I agree to the terms, $5 fee" is ticked',go),('book two seats',ticked,[dict(click='e7')])):self.assertEqual(runs(words,box,steps),steps[0],box)
    def test_a_video_about_how_to_is_not_a_lesson(self):
        for words,lesson in (('open a youtube video about how to tie a tie',False),('find me a recipe on how to make bread',False),('show me how to print',True),('how do i print',True),("I'm on the page, how to save it?",True)):self.assertEqual(live.wants_showing(words),lesson,words)
    def test_nobody_is_asked_for_what_the_screen_says(self):
        l=live.Live('Home','# window "My place"\ne1 StaticText = "Address: 68 Willow Lane, Dunmore"\ne2 TextField "Phone"\ne3 StaticText = "Give your phone: it helps"')
        self.assertEqual(l.already_shown('{"names":["address"]}'),'“Address: 68 Willow Lane, Dunmore”')
        for args in ('{"names":["email"]}','{"names":["date of birth"]}','','nonsense','{"names":"address"}'):self.assertEqual(l.already_shown(args),'',args)
    def test_a_deed_nobody_did_is_not_believed(self):
        for said in ("It's booked.",'Paid.','The photo has been deleted.','OK. Your table is booked for 7.'):
            l=live.Live('Notes','# window "Notes"\ne1 Button "New"');l.typed='can you book me a table';l.end=('say',said);step,what=l.judge()
            self.assertEqual(step,'continue',said);self.assertIn('nothing has been opened',what['note']);l.end=('say',said);step,what=l.judge();self.assertEqual(what['outcome'],'partial',said)
        for said in ('It is already turned off.','Nothing was deleted.','Tell me the number and it will be booked.','Sent items are in the Sent folder.','Should it be deleted?'):self.assertFalse(live.happened(said),said)
    def test_a_failure_is_not_filed_as_done(self):
        for said,asked in (('Friday’s lesson is full, so I couldn’t book it. Tuesday has 6 places.','book friday'),('I still can’t start the scan. It shows Connection lost.','start the scan'),
                           ("The scan hasn't started.",'start the scan'),('Your headphones are known to this Mac but not connected.','my headphones wont connect')):self.assertTrue(live.owns_up(said,asked),said)
        for said,asked in (('Sent Joan: “Sorry, I can’t make it.”','tell joan i cant make it'),('The form is filled in and not sent yet.','fill it in but dont send it'),('Turned off notifications.','stop it pinging'),
                           ('Prices are left off the slip. The order is not placed.','its a present, hide the price'),('Playing the video.','play it'),('Your headphones are not connected any more.','disconnect my headphones')):self.assertFalse(live.owns_up(said,asked),said)

class StreamTests(unittest.TestCase):
    def test_who_wants_a_lesson_and_who_wants_it_done(self):
        for words,lesson in (("Nowhere on this page can I see how to give £15 every month. That's what I want set up, please.",False),("I can't work out how to export this. Can you show me?",True),("I don't know how to export this",True),("how do I export this",True)):self.assertEqual(live.wants_showing(words),lesson,words)
    def test_each_command_is_ready_when_its_brace_closes(self):
        whole=json.dumps(dict(do=[dict(verb='type',on='',text='a "q" } {\n'),dict(verb='click',on='e2',text='')]))
        l=lane();seen=[]
        for c in whole:
            l.feed(c)
            if len(l.lines)>len(seen):seen=list(l.lines);first=l.stream.text if len(seen)==1 else first
        self.assertEqual(seen,[('step',dict(type='a "q" } {\n')),('step',dict(click='e2'))])
        self.assertLess(len(first),len(whole)-20)
    def test_shortened_and_nested_commands(self):
        l=lane();l.feed('{"do":[{"do":[{"click":"e1"},{"set":"e2","text":"x"}]},{"done":"Fern","text":"Saved"}]}')
        self.assertEqual([v for _,v in l.lines],[dict(click='e1'),dict(set='e2',value='x')])
        self.assertEqual(l.end,('done',('Saved',('if','Fern'))))
    def test_unusable_command_stops_the_batch(self):
        l=lane();l.feed('{"do":[{"zap":1},{"click":"e1"}]}');l.writing=False
        self.assertIsNone(l.next());self.assertEqual(l.judge()[0],'continue')

    def test_every_kind_of_press_becomes_its_step(self):
        for verb,on,step in (('double','e4',dict(double_click='e4')),('right','430,620',dict(right_click=[430,620])),('click','×',dict(click='×'))):
            self.assertEqual(live.command(dict(verb=verb,on=on,text='')),('step',step))
    def test_a_switch_proves_itself_by_its_value(self):
        before='App pid=1 front\n# window "Setup"\ne1 CheckBox "Shuffle" = "0"'
        self.assertEqual(self.proof(before,'true',before.replace('= "0"','= "1"'))[0],'verified')
        self.assertIsNone(self.proof(before,'true',before))
        on=before.replace('= "0"','= "1"');self.assertIsNone(self.proof(on,'true',on))
    def proof(self,before,value,after):
        l=lane(before);l.last=dict(set='e1',value=value);l.prior=before;l.view=after
        return l.effect()

class SafetyTests(unittest.TestCase):
    def test_a_longer_name_does_not_take_the_place_of_an_exact_one(self):
        view='e14 Button "Edit, Green Park West"\ne15 Button "Edit, Green Park"\ne16 TextField "Seats, Green Park West"\ne17 TextField "Seats, Green Park"'
        for verb,on in [('set','e16 Seats, Green Park West'),('click','e14'),('set','e16')]:
            with self.subTest(verb=verb,on=on):
                l=lane(view);l.typed='Change Green Park to 22 seats'
                l.accept(dict(verb=verb,on=on,text='22' if verb=='set' else ''))
                self.assertIsNone(l.next())
                self.assertIn('Green Park West',l.halt)
                self.assertIn('Green Park',l.halt)
                self.assertFalse(l.acted)
        for words,on in [('22 seats for Green Park West','e16'),('22 seats for Green Park','e17'),('make them both 22 seats','e16'),('set the west one in Green Park to 22 seats','e16')]:
            l=lane(view);l.typed=words;l.accept(dict(verb='set',on=on,text='22'))
            self.assertEqual(l.next()[1]['steps'][0]['set'],on)
        # Told once and chosen again, it is what they meant.
        l=lane(view);l.typed='Change Green Park to 22 seats'
        for _ in range(2):l.halt='';l.accept(dict(verb='set',on='e16',text='22'));got=l.next()
        self.assertEqual(got[1]['steps'][0]['set'],'e16')

    def test_one_agreement_covers_one_step(self):
        l=lane();risky=lambda s:s.get('click') in ('e2','e3')
        for i in (1,2,3,4):l.accept(dict(verb='click',on=f'e{i}',text=''))
        self.assertEqual([step(l,consequential=risky)['steps'] for _ in range(4)],[[dict(click=f'e{i}')] for i in (1,2,3,4)])
    def test_return_is_pressed_alone(self):
        l=lane();l.accept(dict(verb='click',on='e1',text=''));l.accept(dict(verb='key',on='',text='return'))
        self.assertEqual(len(step(l)['steps']),1);self.assertEqual(len(step(l)['steps']),1)
    def test_nothing_more_runs_after_a_window_closes(self):
        l=lane();l.accept(dict(verb='click',on='e1',text=''));tool,args=l.next()
        l.accept(dict(verb='type',on='',text='x'))
        l.record(tool,args,True,'# change since the last read: 1 window closed: "A". 1 open now.')
        self.assertIsNone(l.next())
    def test_failure_drops_the_rest(self):
        l=lane();[l.accept(dict(verb='click',on=f'e{i}',text='')) for i in (1,2)]
        args=l.next()[1];l.record('act',args,True,'0 of 2 steps ran. Step 1 could not run: unknown id. It had no effect.')
        self.assertFalse(l.acted);self.assertIsNone(l.next());self.assertIn('could not run',l.judge()[1]['note'])

class ReviewTests(unittest.TestCase):
    CLOSED='# change since the last read: 1 window closed: "A". 1 open now.'
    def test_a_line_written_after_a_close_never_reaches_the_next_window(self):
        l=lane();l.accept(dict(verb='click',on='e1',text=''));step(l,self.CLOSED)
        l.accept(dict(verb='type',on='',text='x'));self.assertIsNone(l.next());self.assertIn('closed',l.halt)
    def test_a_window_the_app_did_not_open_voids_the_rest(self):
        for change,runs in (('1 window opened: "B"',True),('"B" is now in front',False)):
            l=lane();[l.accept(dict(verb='click',on=f'e{i}',text='')) for i in (1,2)]
            step(l,'1 of 2 steps ran, then the window changed.\n# change since the last read: '+change+'. 2 open now.')
            self.assertEqual(bool(l.next()),runs)
    def test_speech_pauses_a_batch_without_losing_it(self):
        l=lane();[l.accept(dict(verb='click',on=f'e{i}',text='')) for i in (1,2)]
        step(l,'1 of 2 steps ran, then the user started speaking.');self.assertEqual(step(l)['steps'],[dict(click='e2')])
    def test_a_withdrawn_step_keeps_its_place(self):
        l=lane();[l.accept(dict(verb='click',on=f'e{i}',text='')) for i in (1,2)]
        call=l.next();l.put_back(*call);self.assertEqual(l.next(),call)
    def test_a_failed_open_is_not_an_action(self):
        l=lane();l.accept(dict(verb='app',on='',text='Ghost'));step(l,'Nothing opened. no installed app')
        self.assertFalse(l.acted);self.assertEqual(l.app,'App')
    def test_a_risky_claim_needs_a_measured_difference(self):
        for proof in (('gone','Meadow'),('done','')):
            l=lane('Meadow',risky=True);l.acted=True;l.accept(dict(verb=proof[0],on=proof[1],text='Deleted'));l.writing=False
            self.assertEqual(l.judge()[0],'continue')

class PushbackTests(unittest.TestCase):
    def test_progress_is_not_completion(self):
        for verb in ('say','done'):
            l=lane();l.acted=True
            for verdict in ('continue','hard'):
                l.begin();l.accept(dict(verb=verb,on='',text='Draft saved. Verification is not finished.'))
                l.writing=False
                self.assertEqual(l.judge()[0],verdict)
    def test_status_does_not_bypass_limits(self):
        for flags in (dict(question=True),dict(risky=True),dict()):
            l=lane(**flags);l.acted=True
            text='Still working.' if flags else 'Still working. I need approval.'
            self.assertIsNone(l.unfinished_report(text))
    def test_uncertain_action_never_gets_progress_retry(self):
        l=lane();l.acted=True
        l.record("act",dict(steps=[dict(click="e1")]),False,"Window disappeared")
        l.begin()
        self.assertIsNone(l.unfinished_report("Verification is not finished."))
    def test_progress_then_verification_does_not_replay_the_click(self):
        l=lane("Draft");l.accept(dict(verb="click",on="e1",text=""))
        l.accept(dict(verb="say",on="",text="The review is unfinished."))
        step(l,"Draft opened");l.writing=False
        self.assertEqual(l.judge()[0],"continue")
        l.begin();l.view="Draft opened and reviewed"
        l.accept(dict(verb="done",on="reviewed",text="Review complete."))
        l.writing=False
        self.assertIsNone(l.next())
        self.assertEqual(l.judge()[1]["outcome"],"verified")
    def test_polite_actions_and_followups(self):
        self.assertFalse(live.wants_answer('You know what? Can you just do the main parts?'))
        self.assertTrue(live.wants_answer('Did you stop or are you continuing?'))
        l=lane(question=True);l.hear('What is this?');l.hear('Can you finish it?')
        self.assertFalse(l.question)

    def test_words_instead_of_work_are_pushed_back_once(self):
        for words,want in (('umm just do this','continue'),('can you sort that out','continue'),('have it go through these','continue'),('do i need this','finish'),('whats 12 percent of 250','finish'),('is this right?','finish')):
            l=lane(question=bool(live.QUESTION.search(words)));l.accept(dict(verb='say',on='',text='Please specify.'));l.writing=False
            self.assertEqual(l.judge()[0],want,words)
            l.begin();l.accept(dict(verb='say',on='',text='Hello.'));l.writing=False;self.assertEqual(l.judge()[0],'finish')

class LoadingTests(unittest.TestCase):
    def test_only_what_just_started_loading(self):
        view=lambda *l:'\n'.join(('# window "Shop"',*l));before=view('e1 StaticText = "Idle"','e2 Button "Load"')
        for line in ('e1 StaticText = "Loading"','e70001 StaticText = "Loading data…"','e1 StaticText "Status" = "Please wait..."','e1 Heading "Fetching results…"','e9 ProgressIndicator','e9 BusyIndicator "x"'):
            now=view(line,'e2 Button "Load"');self.assertTrue(live.loading(before,now),line);self.assertFalse(live.loading(now,now),line);self.assertFalse(live.loading(now,before),line)
        for line in ('e1 StaticText = "Loaded 42 records"','e1 Button "Saving…"','e1 StaticText = "Opening hours"','e1 StaticText = "The loading dock"','e1 TextField "Notes" = "Loading"','e1 StaticText = "King"'):
            self.assertFalse(live.loading(before,view(line)),line)
        self.assertFalse(live.loading(view('e1 StaticText = "Loading 3"'),view('e4 StaticText = "Loading 7"')))

class ToldTests(unittest.TestCase):
    """What they asked to be told has to be read, never guessed along with the click that brings it up."""
    def run_one(self,words,after):
        before='# window "Shop"\ne1 StaticText = "Idle"\ne2 Button "Load Data"';l=live.Live('Shop',before,False,live.wants_answer(words));l.spoken=[words];l.begin()
        l.feed('{"do":[{"verb":"click","on":"e2","text":""},{"verb":"done","on":"","text":"There are 2,000 records."}]}');l.finish()
        tool,args=l.next();l.record(tool,args,True,after);self.assertIsNone(l.next());return l.judge(),l
    def test_a_result_that_is_still_loading(self):
        for words in ('Load the data and tell me how many records there are.','load the data'):
            (verdict,data),_=self.run_one(words,'# window "Shop"\ne1 StaticText = "Loading"\ne2 Button "Load Data"');self.assertEqual(verdict,'continue',words);self.assertIn('still loading',data['note'])
    def test_an_answer_written_before_the_read(self):
        after='# window "Shop"\ne1 StaticText = "Found 42 records"\ne2 Button "Load Data"'
        (verdict,data),l=self.run_one('Load the data and tell me how many records there are.',after);self.assertEqual(verdict,'continue');self.assertIn('Answer again',data['note'])
        l.begin();l.feed('{"do":[{"verb":"done","on":"42 records","text":"There are 42 records."}]}');l.finish();self.assertEqual(l.judge()[1]['done'],'There are 42 records.')
        self.assertEqual(self.run_one('load the data',after)[0][0],'continue') # 2,000 was invented

class ChoiceTests(unittest.TestCase):
    """An answer belongs to the choice that is showing."""
    VIEW='# window "Maps"\ne1 RadioButton "Car" = "1" *selected\ne2 RadioButton "Bus" = "0"\ne3 RadioButton "Walking" = "0"\ne4 StaticText = "9 minutes"'
    def test_the_choice_they_asked_about_is_the_one_answered_from(self):
        self.assertEqual(live.unchosen(self.VIEW,'how long would it take me to walk it'),'Walking')
        for words in ('how long by car','how long will it take','is walking or the bus quicker'):self.assertEqual(live.unchosen(self.VIEW,words),'',words)
        self.assertEqual(live.unchosen(self.VIEW.replace('"1" *selected','"0"').replace('Walking" = "0"','Walking" = "1"'),'how long to walk'),'')
    def test_an_answer_about_another_choice_is_not_given(self):
        l=live.Live('Maps',self.VIEW,False,True);l.typed='how long would it take me to walk it'
        l.begin();l.feed('{"do":[{"verb":"say","on":"","text":"Walking takes 9 minutes."}]}');l.finish()
        verdict,data=l.judge();self.assertEqual(verdict,'continue');self.assertIn('“Walking”',data['note'])
        l.begin();l.feed('{"do":[{"verb":"say","on":"","text":"Walking takes 9 minutes."}]}');l.finish();self.assertEqual(l.judge()[0],'finish')

class FormTests(unittest.TestCase):
    VIEW='# window "Cards"\ne1 TextField "To"\ne2 PopUpButton "Greeting" = "Thank you"\ne3 Button "No thanks"\ne4 Button "Make card"\ne5 CheckBox "Offers" = "1"'
    def lane(self):
        l=live.Live('Cards',self.VIEW,False,False);l.typed='make Joan a birthday card';l.begin();return l
    def test_setting_a_button_presses_it(self):
        l=self.lane();l.feed('{"do":[{"verb":"set","on":"e5","text":"false"},{"verb":"set","on":"e4","text":""},{"verb":"look","on":"","text":""}]}');l.finish()
        steps=[]
        while (c:=l.next()):steps+=c[1]['steps'];l.record(*c,True,self.VIEW)
        self.assertEqual(steps,[dict(set='e5',value=False) if steps[0]['value'] is False else dict(set='e5',value='false'),dict(click='e4')])
    def test_a_form_emptied_by_closing_a_box_is_not_sent(self):
        l=self.lane();l.feed('{"do":[{"verb":"set","on":"e2","text":"Happy birthday"},{"verb":"click","on":"e3","text":""},{"verb":"click","on":"e4","text":""},{"verb":"look","on":"","text":""}]}');l.finish()
        ran=[]
        while (c:=l.next()):
            ran+=c[1]['steps'];l.record(*c,True,self.VIEW if any('click' in s for s in c[1]['steps']) else self.VIEW.replace('Thank you','Happy birthday'))
        self.assertNotIn(dict(click='e4'),ran);self.assertIn('no longer says “Happy birthday”',l.halt)
        kept=self.VIEW.replace('Thank you','Happy birthday');l=self.lane();l.feed('{"do":[{"verb":"set","on":"e2","text":"Happy birthday"},{"verb":"click","on":"e3","text":""},{"verb":"click","on":"e4","text":""},{"verb":"look","on":"","text":""}]}');l.finish();ran=[]
        while (c:=l.next()):ran+=c[1]['steps'];l.record(*c,True,kept)
        self.assertIn(dict(click='e4'),ran)
    def test_only_the_go_ahead_is_not_asked_for_in_words(self):
        for words,again in (('Removing these deletes the tasks. Should I delete both?',True),('Which Joan should I remove, Joan Rao or Joan Lund?',False)):
            l=self.lane();l.feed(json.dumps(dict(do=[dict(verb='ask',on='',text=words)])));l.finish();self.assertEqual('Do not ask that in words' in str(l.judge()[1]),again)

class LooseQuotesTests(unittest.TestCase):
    def test_quotation_marks_without_a_backslash_are_read_as_written(self):
        whole='{"do":[{"verb":"click","on":"e1 Say "hi"","text":""},{"verb":"say","on":"","text":"RSVP comes from “répondez”, "please reply." It asks, \\"will you come?\\""}]}'
        for size in (1,7,1000):
            s=live.Stream();got=[]
            for i in range(0,len(whole),size):got+=s.feed(whole[i:i+size])
            self.assertEqual([g['verb'] for g in got],['click','say'],size);self.assertEqual(got[0]['on'],'e1 Say "hi"')
            self.assertEqual(got[1]['text'],'RSVP comes from “répondez”, "please reply." It asks, "will you come?"')
        self.assertEqual(live.Stream().feed('{"do":[{"verb":"say","on":"","text":"It is "half'),[])

class GivingUpTests(unittest.TestCase):
    VIEW='# window "Chat"\ne1 Button "Home"\ne2 Button "Group options"\ne3 StaticText = "214 new"'
    def says(self,words,said,view=None):
        l=live.Live('Chat',view or self.VIEW,False,live.wants_answer(words));l.typed=words;l.begin();l.feed(json.dumps(dict(do=[dict(verb='say',on='',text=said)])));l.finish();return str(l.judge()[1])
    def test_a_way_in_is_tried_before_saying_no(self):
        no='I can’t change the phone from here. On your phone, open Settings > Notifications.'
        self.assertIn('open “Group options”',self.says('stop this lot making my phone ping',no))
        self.assertNotIn('Before saying that',self.says('stop this lot making my phone ping',no,self.VIEW.replace('Group options','Send')))
    def test_saying_what_comes_next_is_not_doing_it(self):
        self.assertIn('Do it now',self.says('i cant read this, its not in english','I can translate that. Let me look at what’s on screen first.'))
        self.assertNotIn('Do it now',self.says('what does this say','It says the shop opens at 9.'))
    def test_a_sum_left_in_a_reply_is_worked_out(self):
        self.assertIn('$20 each',self.says('split this 3 ways, how much each','Split 3 ways, it’s $60/3 each.','# window "Bill"\ne1 StaticText = "Total $60"'))

class MarkTests(unittest.TestCase):
    """Notes drawn over the screen."""
    def lane(self,words='what does this do'):
        l=live.Live('Photos','# window "Photos"\ne4 Slider "Exposure"',False,live.wants_answer(words));l.begin();return l
    def test_notes_are_drawn_and_never_run(self):
        l=self.lane()
        l.feed('{"do":[{"verb":"mark","on":"e4","text":"Overall  brightness"},')
        self.assertEqual(list(l.marks),[('e4','Overall brightness')]);self.assertIsNone(l.next())
        l.feed('{"verb":"mark","on":"Exposure","text":"no such spot"},{"verb":"say","on":"","text":"It brightens (1)."}]}');l.finish()
        self.assertIn('not usable',l.halt or (l.next() or l.halt))
    def test_the_answer_ends_the_request(self):
        for words in ('what does this do','label the parts of this'):
            for end in ('say','done'):
                l=self.lane(words)
                l.feed('{"do":[{"verb":"mark","on":"e4","text":"Brightness"},{"verb":"%s","on":"","text":"It brightens (1)."}]}'%end);l.finish()
                self.assertEqual(l.judge(),('finish',dict(outcome='answer',done='It brightens (1).')),(words,end))
    def test_a_spot_without_a_picture_takes_one(self):
        l=self.lane('archive the thing in the canvas')
        l.feed('{"do":[{"verb":"set","on":"e4","text":"5"},{"verb":"right","on":"p 500,140","text":""},{"verb":"click","on":"Archive","text":""}]}');l.finish()
        self.assertEqual(l.next(),('act',dict(app='Photos',steps=[dict(set='e4',value='5')])));self.assertIsNone(l.next());self.assertEqual(l.end,('see',''))
        for on,steps in (('p 10,20',[dict(right_click=[120,90])]),('p pages, 2 left',[dict(right_click='p pages, 2 left')])):
            l=self.lane();l.picture('/tmp/x.png origin=100,50 size=3200x1000');l.feed('{"do":[{"verb":"right","on":"%s","text":""}]}'%on);self.assertEqual(l.next()[1]['steps'],steps)
    def test_boxes_come_from_the_picture(self):
        l=self.lane();l.picture('/tmp/x.png origin=100,50 size=3200x1000')
        self.assertEqual(l.box('p 10,20,30,40'),'120,90,60,80')
        self.assertEqual(l.box('p 1590,490,100,100'),'3280,1030,20,20') # kept inside
        self.assertEqual(l.box('p 1700,20,30,40'),'p 1700,20,30,40')
        l.feed('{"do":[{"verb":"mark","on":"p 10,20,30,40","text":"Peak"}]}');self.assertEqual(l.marks[0],([120,90,60,80],'Peak'))
    def test_malformed_box_does_not_interrupt_the_stream(self):
        l=self.lane();l.picture('/tmp/x.png origin=0,0 size=200x200')
        for box in ('p .,2,3,4','p 1,2,3.4.5,6','p 1,2,3,..'):
            self.assertEqual(l.box(box),box)
        self.assertIsNone(live.command(dict(verb='mark',on='9'*400+',1,2,3',text='test')))
    def test_no_more_than_fit(self):
        l=self.lane();l.feed('{"do":['+','.join('{"verb":"mark","on":"e%d","text":"n"}'%n for n in range(20))+']}');self.assertEqual(len(l.marks),12)
    def test_more_about_a_note(self):
        l=self.lane('explain 2 more');l.feed('{"do":[{"verb":"mark","on":"#2","text":"%s"},{"verb":"say","on":"","text":"Done."}]}'%('x'*500));l.finish()
        self.assertEqual(list(l.marks),[('#2','x'*400)]);self.assertEqual(l.judge()[0],'finish')
        self.assertIsNone(live.command(dict(verb='mark',on='#x',text='a')))
    def test_overlays_are_notes(self):
        for words in ('provide overlays and show me','overlay','put overlays on this','label each part'):self.assertTrue(live.wants_answer(words),words)
    def test_showing_how_is_a_question(self):
        for words in ('show me how to crop this','walk me through this page','point out the mistakes','what is wrong with this chart'):self.assertTrue(live.wants_answer(words),words)

class RepairTests(unittest.TestCase):
    def test_a_thing_of_theirs_is_not_in_the_app_in_front(self):
        for words,want in {'find the assignment i was working on last week':1,'wheres that rental agreement i downloaded':1,'find the letter i wrote to school':1,'find harbour':0,'where is the save button':0,'open the card i made':0}.items():
            self.assertEqual(live.elsewhere(words,'# window "Index"\ne1 Button "Harbour"'),bool(want),words)
        self.assertFalse(live.elsewhere('find the assignment i was working on','# window "Docs"\ne1 Link "History assignment"'))
    def test_agreeing_to_watch_is_not_watching(self):
        for words,watches,want in (('can you learn what im about to show you',True,'continue'),('watch how i do this',True,'continue'),('can you learn what im about to show you',False,'finish'),('how do whales learn',True,'finish')):
            l=lane('# window "Index"\ne1 Button "Go"');l.question=True;l.watches=watches;l.hear(words);l.begin();l.accept(dict(verb='say',on='',text='I can learn by watching, so please start.'));l.finish()
            got=l.judge();self.assertEqual(got[0],want,words)
            if want=='continue':self.assertIn('taught.watch',json.dumps(got[1]))
    def test_a_repair_written_as_a_button_is_still_the_repair(self):
        for view,kind in (('# window "Finder"\ne1 Button "Go"','use'),('# window "Player"\ne1 Button "unmute"','act')):
            l=lane(view);l.fixes={'unmute':'sound'};l.accept(dict(verb='click',on='unmute',text=''));got=l.next()
            self.assertEqual(got[0],kind)
            if kind=='use':self.assertIn('mend.fix',json.dumps(got[1]))

class SavingTests(unittest.TestCase):
    PANEL='# window "Untitled"\ne7 TextField "Save As:" = "Untitled" *focused\ne8 PopUpButton "Where:" = "Documents"\ne9 Button "Save"'
    def saving(self,words,on,value):
        l=lane(self.PANEL);l.hear(words);l.accept(dict(verb='set',on=on,text=value));l.accept(dict(verb='click',on='e9',text=''));return l,l.next()
    def test_a_name_alone_does_not_choose_the_folder_they_named(self):
        for words in ('save it as Plum in that same folder','put it in /Users/sam/work/ as Plum','save this to my desktop as Plum'):
            for on in ('e7','Save As:'):
                l,first=self.saving(words,on,'Plum');self.assertIsNone(first,words);self.assertIn('full path',l.halt)
                l.begin();l.accept(dict(verb='set',on=on,text='Plum'));self.assertEqual(l.next()[0],'act','told once, then their choice stands')
    def test_paths_other_fields_and_plain_saves_go_through(self):
        for words,on,value in (('save it in that folder as Plum','e7','/Users/sam/Plum'),('save it as Plum','e7','Plum'),('in that folder set the name to Plum','e3','Plum')):
            self.assertEqual(self.saving(words,on,value)[1][0],'act',words)

class DrawingTests(unittest.TestCase):
    """A canvas reads the same however much is drawn on it, so measured strokes stand in for the read."""
    BOARD='# window "Board"\ne1 CheckBox "Pen" = 1'
    def draw(self,l,text):
        l.begin();l.accept(dict(verb='drag',on='1,1;9,9',text=''));l.accept(dict(verb='look',on='',text=''));l.writing=False
        l.record(*l.next(),True,text)
        data=l.judge()[1];return data,l.checkpoint('Board',self.BOARD,l.ran),l.stuck(data)
    def test_strokes_are_progress_on_an_unchanged_read(self):
        l=lane(self.BOARD)
        for _ in range(live.Live.ROUNDS+10):self.assertEqual(self.draw(l,'# drawn: the picture changed along 1 drag\nFresh state:\n'+self.BOARD)[1:],('',False))
        self.assertFalse(l.spent());self.assertEqual(l.strokes,live.Live.ROUNDS+10)
    def test_a_blank_drag_says_to_choose_the_tool_and_repeats_do_not_run_forever(self):
        l=lane(self.BOARD)
        runs=[self.draw(l,'1 of 1 steps ran, then a drag drew nothing.\nFresh state:\n'+self.BOARD) for _ in range(3)]
        self.assertIn('drawing tool',runs[0][0]['note']);self.assertEqual(l.strokes,0);self.assertTrue(runs[-1][1] and runs[-1][2])
    def test_a_finished_drawing_is_looked_at_before_it_counts(self):
        l=lane(self.BOARD);l.begin();l.accept(dict(verb='drag',on='1,1;9,9',text=''));l.accept(dict(verb='done',on='',text='Drew it.'));l.writing=False
        l.record(*l.next(),True,'# drawn: the picture changed along 1 drag\nFresh state:\n'+self.BOARD)
        self.assertEqual(l.judge()[1]['kind'],'see')
        l.begin();l.pictured=True;l.accept(dict(verb='done',on='',text='Drew it.'));l.writing=False
        self.assertEqual(l.judge(),('finish',dict(outcome='observed',done='Drew it.')))

class PassageTests(unittest.TestCase):
    def test_a_counter_is_not_part_of_the_passage(self):
        words=['0/25','since','give','for','late']
        text=foreground.passages('\n'.join(f'e{i} StaticText = "{w}"' for i,w in enumerate(words)))
        self.assertEqual(text,'e0 StaticText = "0/25"\ne1..e4 text run (4 parts) = "since give for late"')

class PictureTests(unittest.TestCase):
    def claim(self,l):l.begin();l.accept(dict(verb='done',on='Nowhere',text='Left full screen.'));l.writing=False;return l.judge()
    def test_doubt_leads_to_a_picture_and_then_an_answer(self):
        l=lane('x');l.acted=True;l.view='y'
        self.assertEqual([self.claim(l)[1]['kind'] for _ in range(2)],['look','see'])
        l.pictured=True;self.assertEqual(self.claim(l)[0],'continue') # the claimed label is still absent
    def test_an_answer_that_stands_on_the_page_opened_for_it_is_enough(self):
        for asked,page,view,ends in (('what time does the zoo close','https://x.com','e1 text run (2 parts) = "closes at 5:00 PM"','answer'),
                                     ('what time does the zoo close','https://x.com','e1 StaticText = "closes late"',None),('what time does the zoo close','','e1 StaticText = "5:00 PM"',None),
                                     ('book the zoo','https://x.com','e1 StaticText = "5:00 PM"',None)):
            l=lane('e1 StaticText = "5:00 PM"');l.acted=True;l.question=bool(live.QUESTION.search(asked));l.page=page;l.view=view
            l.begin();l.accept(dict(verb='done',on='5:00 PM',text='It closes at 5 pm.'));l.writing=False;kind,data=l.judge()
            self.assertEqual(data.get('outcome') if kind=='finish' else None,ends,(asked,page,view))
    def test_scrolling_and_zooming_need_no_proof_and_nothing_else_gets_away_with_it(self):
        view='e1 WebArea "News"'
        for steps,ends in (([dict(key='cmd++'),dict(scroll='e1',dy=400)],'finish'),([dict(key='pagedown')],'finish'),([dict(menu='View > Zoom In')],'finish'),
                           ([dict(scroll='e1',dy=400),dict(click='e1')],'continue'),([dict(key='cmd+w')],'continue'),([dict(key='cmd+s')],'continue')):
            l=lane(view);l.begin();l.accept(dict(verb='done',on='',text='Done.'));l.writing=False;l.acted=True;l.view=view;l.ran=['x'];l.keep(steps);l.last=steps[-1]
            self.assertEqual(l.judge()[0],ends,steps)
        l=lane(view);l.begin();l.accept(dict(verb='done',on='',text='Scrolled.'));l.writing=False;l.view=view;l.ran=['scroll e1'];l.scrolled=True;self.assertEqual(l.judge()[0],'finish')
    def test_flicks_own_note_about_a_picture_is_no_error_on_the_screen(self):
        l=lane('e1 Button "A"');l.last=dict(click='e1');l.prior='e1 Button "A"';l.view=person.LEFT_OUT+'\ne1 Button "B"';self.assertEqual(l.alarm(),'')
        l.view='e1 StaticText "Could not save"';self.assertIn('Could not save',l.alarm())
    def test_a_picture_never_settles_a_risky_request(self):
        l=lane('x',risky=True);l.acted=l.pictured=True;l.view='x';self.assertEqual(self.claim(l)[0],'continue');self.assertIsNone(l.settle_for())

class ConsentTests(unittest.TestCase):
    def test_writing_is_not_sending(self):
        for words,asks in (('draft an email to Sam',True),('email Sam that I am late',True),('draft it and send it',True),
                           ("reply but don't send it yet",True),('write a prompt in the chat',True),('compose a message',True),('open this chat',True),('read the latest messages in whatsapp',True),('summarise my email from Sam',True),
                           ('message Sam that I am late',True),('start a new thread with astra',True),('tell mum I am home',True),('open the chat with Sam',True)):
            self.assertEqual(bool(foreground.consequence(dict(steps=[dict(click='e1')]),dict(e1=('Button','Send')),'',words)),asks,words)
    def test_a_point_is_judged_by_what_it_presses(self):
        seen={(10,20):('Button','Delete everything')}
        self.assertEqual(foreground.consequence(dict(steps=[dict(click=[10,20])]),seen,'','tap here'),'Delete everything')
    def test_one_agreement_covers_one_step(self):
        risky=lambda s:s.get('click')=='del'
        for steps,n in (([dict(click='a'),dict(click='del')],1),([dict(click='del'),dict(click='del')],1),([dict(type='x'),dict(key='return')],1),([dict(click='a')]*3,3)):
            self.assertEqual(foreground.portion(steps,risky),n)

class ProofTests(unittest.TestCase):
    def run_one(self,before,after,proof,word='done'):
        l=lane(before);l.accept(dict(verb='click',on='e1',text=''));l.accept(dict(verb=word,on=proof,text='Saved'));step(l,after);l.writing=False
        return l.judge()
    def test_opening_existing_item_does_not_verify_failed_creation(self):
        l=lane('Index');l.acted=True;l.view='Fern'
        l.accept(dict(verb='done',on='Fern',text='Fern already exists and is open; a duplicate could not be created.'))
        l.writing=False
        self.assertEqual(l.judge()[1]['outcome'],'partial')
    def test_typed_value_on_next_read(self):
        for screen,want in [('Copy blue sky','continue'),('Copy blue sky Entry blue sky','finish')]:
            l=lane('Copy blue sky');l.accept(dict(verb='type',on='',text='blue sky'));step(l,screen)
            l.begin();l.accept(dict(verb='done',on='',text='Entered text'));l.writing=False
            self.assertEqual(l.judge()[0],want)
    def test_fresh_read_needs_evidence(self):
        for risky in (False,True):
            for after,proof in [('Save',''),('Save 09:22',''),('Save 09:22','Save'),('Clock','Save')]:
                l=lane('Save',risky=risky);l.acted=True;l.view=after;l.begin()
                l.accept(dict(verb='done',on=proof,text='Saved'));l.writing=False
                self.assertEqual(l.judge()[0],'continue')
                if not risky:self.assertEqual(l.settle_for()['outcome'],'partial')
    def test_new_wording_is_proof(self):self.assertEqual(self.run_one('Draft','Draft Fern','Fern')[0],'finish')
    def test_old_wording_is_not(self):self.assertEqual(self.run_one('Fern','Fern','Fern')[0],'continue')
    def test_disappearance(self):
        self.assertEqual(self.run_one('window "A" window "A"','window "A"','A','gone')[0],'finish')
        self.assertEqual(self.run_one('window "A"','window "A"','A','gone')[0],'continue')
    def test_a_deleted_name_confirms_on_a_fresh_read(self):
        for left,want in (('Harbour','finish'),('Harbour Meadow','continue')):
            l=lane('Harbour Meadow',risky=True);l.accept(dict(verb='click',on='e1',text=''));l.accept(dict(verb='done',on='Meadow',text='Deleted'));step(l,left);l.writing=False
            self.assertEqual(l.judge()[0],'continue')
            l.begin();l.accept(dict(verb='done',on='Meadow',text='Deleted'));l.writing=False
            self.assertEqual(l.judge()[0],want)
    def test_measured_close_beats_an_identical_window(self):
        after='# change since the last read: 1 window closed: "A"; "A", which was already open behind it, is now in front and was not touched. 1 open now.\nFresh state:\n# window "A"'
        self.assertEqual(self.run_one('window "A" other "A"',after,'A','gone')[0],'finish')
    def test_second_copy_is_not_done(self):
        self.assertIn('second copy',self.run_one('','Fern. "Fern" was ALREADY open, so this is a second copy.','Fern')[1]['note'])
    def test_claims_need_a_step_or_the_named_proof(self):
        l=lane('x');l.accept(dict(verb='done',on='',text='Done'));l.writing=False;self.assertEqual(l.judge()[0],'continue')
        l=lane('x');l.acted=True;l.view='nothing here';l.accept(dict(verb='done',on='Saved ok',text='Done'));l.writing=False;self.assertEqual(l.judge()[0],'continue')
    def test_words_after_acting_are_not_a_result(self):
        l=lane();l.accept(dict(verb='click',on='e1',text=''));l.accept(dict(verb='say',on='',text='All sorted'));step(l,'view');l.writing=False
        self.assertEqual(l.judge()[0],'continue')
class PlainDoneTests(unittest.TestCase):
    """A "done" written before its result could be read stands only on what the last step did."""
    FORM='App pid=1 front\n# window "New card"\ne11 TextField "Name" = ""\ne12 Button "Save"'
    PLAYER='App pid=1 front\n# window "Player"\ne1 Button "Play"\ne2 StaticText "0:41 of 3:10"\ne3 Button "Shuffle" = 0'
    WINDOWS='App pid=1 front\n# other windows (state all:true to read): "Meadow"\n# window "Index"\ne10 Button "Close window"'
    def judge(self,before,commands,after,**kw):
        l=lane(before,**kw)
        for verb,on,text in commands:l.accept(dict(verb=verb,on=on,text=text))
        while l.lines:step(l,after)
        l.writing=False;return l.judge()
    def test_a_failure_message_outweighs_the_claim_and_the_typed_proof(self):
        failed=self.FORM.replace('= ""','= "Fern"')+'\ne13 StaticText "A card named Fern already exists."'
        for proof in ('','Fern'):
            verdict,data=self.judge(self.FORM,[('set','e11','Fern'),('click','e12',''),('done',proof,'Saved Fern.')],failed)
            self.assertEqual(verdict,'continue',proof);self.assertIn('already exists',data['note'])
    def test_a_failure_message_that_was_already_there_is_not_new(self):
        before=self.PLAYER+'\ne9 StaticText "Last sync failed"'
        self.assertEqual(self.judge(before,[('click','e3',''),('done','','Shuffle on.')],before.replace('= 0','= 1'))[0],'finish')
    def test_numbers_that_move_by_themselves_prove_nothing(self):
        verdict,data=self.judge(self.PLAYER,[('click','e1',''),('done','','Pressed play.')],self.PLAYER.replace('0:41','0:44'))
        self.assertEqual(verdict,'continue');self.assertIn('could not see',data['note'])
    def test_the_pressed_control_reading_differently_is_proof(self):
        verdict,data=self.judge(self.PLAYER,[('click','e3',''),('done','','Turned on shuffle.')],self.PLAYER.replace('= 0','= 1'))
        self.assertEqual((verdict,data['outcome']),('finish','verified'))
    def test_only_the_requested_result_is_evidence(self):
        for label in ('New message','Connected','Pause backup','Pause'):
            after=self.PLAYER+f'\ne4 Button "{label}"'
            for quote in ('','Pause'):
                verdict,data=self.judge(self.PLAYER,[('click','e1',''),('done',quote,'Started it.')],after)
                self.assertEqual(verdict,'finish' if quote and label=='Pause' else 'continue',(label,quote))
    def test_partial_typing_is_not_success(self):
        text='one two three four five six seven eight nine ten'
        after=self.FORM.replace('= ""','= "one two three four five six seven eight"')
        self.assertEqual(self.judge(self.FORM,[('type','',text),('done','','Typed.')],after)[0],'continue')
    def test_a_window_change_from_an_earlier_round_is_not_this_ones(self):
        l=lane('x');l.accept(dict(verb='click',on='e1',text=''));l.accept(dict(verb='look',on='',text=''))
        step(l,'# change since the last read: 1 window opened: "A". 2 open now.\ny');l.writing=False;l.judge()
        l.begin();l.accept(dict(verb='click',on='e9',text=''));l.accept(dict(verb='done',on='',text='Done'));step(l,'y');l.writing=False
        self.assertEqual(l.judge()[0],'continue')
    def test_a_window_change_across_the_last_step_is_proof(self):
        after='# change since the last read: 1 window closed: "Tips". 1 open now.\nFresh state:\nApp pid=1 front\n# window "Index"'
        verdict,data=self.judge('App pid=1 front\n# window "Tips"\ne2 Button "Close"',[('click','e2',''),('done','','Closed Tips.')],after)
        self.assertEqual((verdict,data['outcome']),('finish','verified'))
    def test_a_window_menu_item_is_judged_by_what_is_in_front(self):
        moved='App pid=1 front\n# other windows (state all:true to read): "Index"\n# window "Meadow"\ne20 Button "Close window"'
        for after,want in ((moved,'finish'),(self.WINDOWS,'continue'),(self.WINDOWS+'\ne11 StaticText "Synced"','continue')):
            self.assertEqual(self.judge(self.WINDOWS,[('menu','','Window > Meadow'),('done','','Meadow is in front.')],after)[0],want,after)
    def test_entered_text_must_appear(self):
        for after,want in ((self.FORM.replace('= ""','= "Fern"'),'finish'),(self.FORM,'continue')):
            self.assertEqual(self.judge(self.FORM,[('set','e11','Fern'),('done','','Named it Fern.')],after)[0],want)
    def test_what_a_companion_step_wrote_is_not_the_press_working(self):
        self.assertEqual(self.judge(self.FORM,[('set','e11','Fern'),('click','e12',''),('done','','Saved Fern.')],self.FORM.replace('= ""','= "Fern"'))[0],'continue')
    def test_a_cut_read_is_no_baseline(self):
        cut=self.PLAYER.replace('e2','[... omitted ...]\ne2')
        self.assertEqual(self.judge(cut,[('click','e1',''),('done','','Pressed play.')],cut+'\ne4 Button "Pause"')[0],'continue')
    def test_a_risky_request_never_stands_on_a_plain_done(self):
        after=self.PLAYER+'\ne4 StaticText "Moved to Trash"'
        self.assertEqual(self.judge(self.PLAYER,[('click','e1',''),('done','','Deleted it.')],after,risky=True)[0],'continue')
    def test_a_proof_that_is_on_screen_with_an_effect_stands(self):
        after=self.WINDOWS.replace('"Meadow"\n# window "Index"','"Index"\n# window "Meadow"')
        self.assertEqual(self.judge(self.WINDOWS,[('menu','','Window > Meadow'),('done','Meadow','Brought it up.')],after)[0],'finish')
        self.assertEqual(self.judge(self.WINDOWS,[('menu','','Window > Meadow'),('done','Harbour','Brought it up.')],after)[0],'continue')

class FreshReadTests(unittest.TestCase):
    """A result whose wording was already on screen stands only on a relevant line that is new since the request began."""
    PRACTICE='App pid=1 front\n# window "Practice"\ne11 StaticText "Line to enter: amber field north quiet"\ne12 TextArea "Your entry" = ""\ne13 StaticText "Not complete"'
    def after_look(self,before,after,proof,risky=False):
        l=lane(before,risky=risky)
        for verb,on,text in (('click','e12',''),('type','','amber field north quiet'),('look','','')):l.accept(dict(verb=verb,on=on,text=text))
        while l.lines:step(l,after)
        l.writing=False;l.judge()
        l.begin();l.accept(dict(verb='done',on=proof,text='Completed it.'));l.writing=False
        return l.judge()
    def bare(self,before,after,proof):
        l=live.Live('App',before);l.acted=True;l.view=after;l.begin()
        l.accept(dict(verb='done',on=proof,text='Saved'));l.writing=False
        return l.judge()[0]
    def test_a_status_that_flipped_is_proof(self):
        after=self.PRACTICE.replace('= ""','= "amber field north quiet"').replace('"Not complete"','"Complete"')
        for proof in ('Complete',''):self.assertEqual(self.after_look(self.PRACTICE,after,proof)[0],'finish',proof)
        self.assertEqual(self.bare('e1 StaticText "Not complete"','e1 StaticText "Complete"','Complete'),'finish')
        self.assertEqual(self.bare('e1 StaticText "Not saved"','e1 StaticText "Saved"','Saved'),'finish')
        self.assertEqual(self.bare('e1 Button "Mark complete"\ne2 StaticText "Open"','e1 Button "Mark incomplete"\ne2 StaticText "Complete"','Complete'),'finish')
    def test_a_flip_in_the_same_round_is_settled_at_once(self):
        l=lane(self.PRACTICE);l.accept(dict(verb='click',on='e12',text=''));l.accept(dict(verb='done',on='Complete',text='Done'))
        step(l,self.PRACTICE.replace('"Not complete"','"Complete"'));l.writing=False
        self.assertTrue(l.settled());self.assertEqual(l.judge()[0],'finish')
    def test_a_failure_that_contains_the_words_is_not_proof(self):
        for before,after,proof in [('Save','Save failed','Save'),('e1 Button "Save"','e1 Button "Save"\ne2 StaticText "Save failed"','Save'),
                                   ('e1 Button "Mark complete"\ne2 StaticText "Open"','e1 Button "Mark incomplete"\ne2 StaticText "Complete"\ne3 StaticText "Could not sync"','Complete'),
                                   ('e1 StaticText "Complete"','e1 StaticText "Not complete"','Complete'),
                                   ('e1 StaticText "Saved"','e1 StaticText "Not saved"','Saved')]:
            self.assertEqual(self.bare(before,after,proof),'continue',(before,after))
    def test_an_unrelated_notification_is_not_proof(self):
        before='e1 StaticText "Not complete"'
        for after,proof in [(before+'\ne2 StaticText "New message from Sam"',''),(before+'\ne2 StaticText "New message from Sam"','Complete'),
                            (before+'\ne2 StaticText "Updated 09:22"','Complete')]:
            self.assertEqual(self.bare(before,after,proof),'continue',(after,proof))
    def test_wording_that_was_already_there_is_not(self):
        self.assertEqual(self.after_look(self.PRACTICE,self.PRACTICE,'Not complete')[0],'continue')
        self.assertEqual(self.after_look(self.PRACTICE,self.PRACTICE,'')[0],'continue')
    def test_only_numbers_moving_is_not(self):
        clock='e1 StaticText "Complete 1 of 3"'
        self.assertEqual(self.bare(clock,clock.replace('1 of 3','2 of 3'),'Complete'),'continue')
    def test_a_cut_start_is_no_baseline(self):
        cut=self.PRACTICE.replace('e13','[... omitted ...]\ne13')
        self.assertEqual(self.after_look(cut,cut.replace('"Not complete"','"Complete"'),'')[0],'continue')
        self.assertFalse(live.flipped(('if','Complete'),cut,cut.replace('"Not complete"','"Complete"')))
        self.assertFalse(live.flipped(('if','Complete'),'','e1 StaticText "Complete"'))
    def test_a_risky_request_still_names_its_proof(self):
        after=self.PRACTICE.replace('"Not complete"','"Complete"')
        self.assertEqual(self.after_look(self.PRACTICE,after,'',risky=True)[0],'continue')
        self.assertEqual(self.after_look(self.PRACTICE,after,'Complete',risky=True)[0],'finish')

class QuestionTests(unittest.TestCase):
    def test_question_is_pushed_back_once_unless_risky(self):
        for risky,want in ((False,'continue'),(True,'finish')):
            l=lane(risky=risky);l.accept(dict(verb='ask',on='',text='Which?'));l.writing=False;self.assertEqual(l.judge()[0],want)

class MeasuredZoomTests(unittest.TestCase):
    words="In Freeform zoom out twice, read the zoom percentage, then restore 100% and tell me both percentages. Leave the artwork untouched."
    def route(self,**flags):
        return live.ZoomRoute.parse(dict(direct=True,focus='Freeform',text=self.words,**flags))
    def view(self,n,title='Test'):
        return f'# window "{title}"\ne1 Button "Decrease zoom"\ne2 MenuButton "Zoom" = "{n}%"\ne3 Button "Increase zoom"'
    def test_read_each_step(self):
        r=self.route()
        self.assertEqual([r.advance(self.view(n)) for n in [100,75,50,75,100]],[('click','e1'),('click','e1'),('click','e3'),('click','e3'),('done','Zoom reached 50%, then returned to 100%.')])
    def test_no_repeated_click_or_wrong_board(self):
        r=self.route();r.advance(self.view(100))
        for state in [self.view(100),self.view(125),self.view(75,'Other')]:
            self.assertEqual(r.advance(state)[0],'inspect')
        self.assertEqual(self.route().advance(self.view(80))[0],'fallback')
        for flag in ('review','background','context','image','recovery'):self.assertIsNone(self.route(**{flag:True}))
class MissingRowTests(unittest.TestCase):
    def test_only_unique_unvalued_requested_rows(self):
        row='e91 Button "Address"'
        self.assertEqual(live.missing_row('Read the street address',row),('e91','Address'))
        for words in ('read my email address','show IP address','read the price','close it'):
            self.assertIsNone(live.missing_row(words,row))
        for view in (row+' = "Sydney"',row+'\ne92 Button "Address"',row+'\nFresh state:\ne9 Button "Close"'):
            self.assertIsNone(live.missing_row('Read address',view))

class PlaceChoiceTests(unittest.TestCase):
    def test_category_and_card_must_match(self):
        view='e1 Button "Harbour, Cafe · Sydney"\ne2 Button "Harbour, Restaurant · Sydney"'
        words='The cafe one. Open its place card and read the street address. Do not add a stop.'
        route=live.PlaceChoice.parse(words,view)
        self.assertEqual(route.advance(view),('click','e1'))
        self.assertEqual(route.advance(view)[0],'inspect')
        for title in ('Harbour, Restaurant','Other, Cafe','Harbour, Cafe'):
            card=f'e3 Heading "{title}"\ne4 Button "Address"'
            self.assertEqual(route.advance(card)[0],'read' if title=='Harbour, Cafe' else 'inspect')
        for bad in (view+'\nAdd Stop',view+'\n'+view,view.splitlines()[0]):
            self.assertIsNone(live.PlaceChoice.parse(words,bad))
        self.assertIsNone(live.PlaceChoice.parse(words+' Send it.',view))

class ObservationTests(unittest.TestCase):
    def test_selection_not_assumed(self):
        words='Open Clock and tell me which tab is selected and the names of the other tabs. Do not start or change anything.'
        view='e1 RadioButton "World Clock" = "0"\ne2 RadioButton "Timers" = "1"'
        self.assertEqual(live.tab_answer(words,'Clock',view),'Timers is selected. Other tabs: World Clock.')
        self.assertIsNone(live.tab_answer(words,'Clock',view.replace('"0"','"1"')))
        self.assertIsNone(live.tab_answer(words+' Start a timer','Clock',view))
        self.assertIsNone(live.tab_answer(words,'Maps',view))
    def test_offscreen_and_retry(self):
        self.assertEqual(live.missing_row('address','e4 Button "Address" (off-screen)'),('e4','Address'))
        r=live.ZoomRoute.parse(dict(direct=True,text='Zoom in twice',focus='Freeform'))
        v='# window "Board"\ne1 Button "Increase zoom"\ne2 MenuButton "Zoom" = "100%"'
        r.advance(v)
        self.assertFalse(r.retry_unchanged(v.replace('Board','Other')))
        self.assertFalse(r.retry_unchanged(v.replace('100','125')))
        self.assertTrue(r.retry_unchanged(v))
        self.assertFalse(r.retry_unchanged(v))

if __name__=='__main__':unittest.main()

class LongTaskTests(unittest.TestCase):
    def test_revisit_and_recovery(self):
        task=live.Live('Clock')
        task.rounds=6
        for i,label in enumerate(['A','B','A','B']):
            note=task.checkpoint('Clock',f'e{i} Button "{label}"',['click'])
            if i==1:self.assertEqual(task.effort_for_step('low'),'low')
        self.assertIn('different route',note)
        self.assertEqual(task.effort_for_step('low'),'medium')
        task.checkpoint('Clock','e45 Button "Next"',['click'])
        self.assertEqual(task.effort_for_step('low'),'low')
        self.assertEqual(task.effort_for_step('high'),'high')

    def test_background_tab_question(self):
        view='e1 RadioButton "Clock" = "0"\ne2 RadioButton "Timers" = "1"'
        self.assertEqual(live.tab_answer('In the background, which tab is selected in Clock and list the other tabs?', 'Clock',view),'Timers is selected. Other tabs: Clock.')

    def test_return_to_initial_screen(self):
        for risky in [False,True]:
            task=lane('Lap No.',risky=risky)
            task.return_requested=True
            task.record('act',dict(steps=[dict(click='e1')]),True,'Timer duration')
            task.record('act',dict(steps=[dict(click='e2')]),True,'Lap No.')
            task.begin()
            task.accept(dict(verb='done',on='Lap No.',text='Back on Stopwatch.'))
            task.writing=False
            self.assertEqual(task.judge()[0]=='finish',not risky)
