"""The second reader, and what the program works out itself instead of trusting a model with it. No provider, no desktop."""
import json, sys, unittest
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import arithmetic, live, witness

PAGE='# window "Shop"\ne1 Switch "Alerts" = "1"\ne2 Button "Add Fern"\ne3 StaticText = "$39"\ne4 Button "Add Moss"\ne5 StaticText = "$28"\ne6 StaticText "Basket: empty"'
def lane(*commands,view=PAGE,after=None,acted=None,**words):
    l=live.Live('Shop',view);l.typed=words.get('words','put the cheapest in my basket');l.question=words.get('question',False);l.begin()
    for verb,on,text in commands:l.accept(dict(verb=verb,on=on,text=text))
    while l.lines:
        call=l.next()
        if not call:break
        l.record(*call,True,after or view)
    if acted is not None:l.acted=acted
    l.finish();return l

class Reader(unittest.TestCase):
    def test_it_sees_names_and_states_not_ids_or_bare_numbers(self):
        self.assertEqual(witness.lines(PAGE)[1],'Switch "Alerts" is on')
        self.assertEqual(witness.readable('e9 CheckBox "Offers" = 0'),'e9 CheckBox "Offers" is not ticked');self.assertEqual(witness.readable('e9 TextField "Count" = "1"'),'e9 TextField "Count" = "1"')
    def test_only_a_usable_answer_counts(self):
        for bad in (None,'','yes','{"verdict":"maybe"}','{"verdict":',[]):self.assertIsNone(witness.verdict(bad))
        self.assertEqual(witness.verdict('Here: {"verdict":"no","note":" Set  it. ","tell":""} ok'),dict(verdict='no',note='Set it.',tell=''))
    def test_a_form_that_went_through_is_told_from_one_that_was_refused(self):
        blank=['TextField "To"','PopUpButton "Kind" = "Plain"'];steps=['set TextField "To" to "Priya", and it held that value','set PopUpButton "Kind" to "Gold", and it held that value','pressed Button "Make"']
        sent=witness.went_in(steps,blank,blank);self.assertIn('"Kind" = "Gold"',sent);self.assertIn('Button "Make"',sent)
        self.assertEqual(witness.went_in(steps,blank,['TextField "To" = "Priya"','PopUpButton "Kind" = "Gold"']),'')  # still filled in
        # A page that saves each tick as it is made has sent nothing, and a tick that is still there hasn't gone back.
        ticks=['set Toggle "Read receipt" to "true", and it held that value','set Toggle "Copy to me" to "false", and it held that value','pressed Button "More days"'];on=witness.lines('e1 Toggle "Read receipt" is on\ne2 Toggle "Copy to me" is off\ne3 TextField "Note" = "Hi"')
        self.assertEqual(witness.went_in(ticks,on,on),'')
        self.assertEqual((witness.standing(on,'Toggle "Read receipt"'),witness.standing(on,'Toggle "Copy to me"'),witness.standing(['CheckBox "Milk" is not ticked'],'CheckBox "Milk"')),('true','false','false'))
        self.assertEqual(witness.went_in(ticks+['set TextField "Note" to "Bye", and it held that value','pressed Button "Clear"'],on,on),'')
        self.assertEqual(witness.went_in(steps[:2],blank,blank),'')                                                    # nothing was pressed
        self.assertEqual(witness.went_in(steps,blank,['StaticText "Thanks"']),'')                                      # another page
    def test_the_question_carries_the_request_and_what_changed_as_data(self):
        asked=witness.question('turn alerts off','Turned off.',PAGE,PAGE.replace('= "1"','= "0"'),['set it'],['# change: none'])
        data=json.JSONDecoder().raw_decode(asked.partition('Data:\n')[2])[0];self.assertEqual((data['person_asked'],data['new_on_screen'],data['no_longer_on_screen']),('turn alerts off','Switch "Alerts" is off','Switch "Alerts" is on'))

class Claims(unittest.TestCase):
    def test_work_on_screen_is_never_taken_on_trust(self):
        done=PAGE.replace('Basket: empty','Basket: 1 Fern')
        # The words it quotes are new, and it is still the wrong one.
        l=lane(('click','e2',''),('done','Basket: 1 Fern','Added the cheapest.'),after=done);self.assertEqual(l.claim(),'Added the cheapest.')
        self.assertEqual(lane(('already','Alerts','Alerts are on.')).claim(),'Alerts are on.')
        self.assertEqual(lane(('click','e2',''),('say','','It says one.'),question=True,after=done).claim(),'It says one.')
    def test_what_rests_on_no_screen_is_left_alone(self):
        self.assertIsNone(lane(('say','','It is 12.'),question=True).claim())
        self.assertIsNone(lane(('look','','')).claim())
        l=lane(('done','','Sorted.'));l.settled_by='Moved 3 files.';self.assertIsNone(l.claim())
    def test_each_answer_leads_somewhere(self):
        l=lane(('click','e2',''),('done','','Added it.'),after=PAGE+'\ne7 StaticText "1 item"');said=l.claim()
        self.assertEqual(l.heard(dict(verdict='yes',note='',tell=''),said)[1]['outcome'],'verified')
        self.assertEqual(l.heard(dict(verdict='stuck',note='',tell='Still there: only Walt can delete it.'),said)[1]['outcome'],'partial')
        kind,told=l.heard(dict(verdict='no',note='Moss is cheaper.',tell=''),said);self.assertEqual(kind,'continue');self.assertIn('Moss is cheaper.',told['note']);self.assertIn('Never repeat a step that sends',told['note'])
        for _ in range(3):kind,told=l.heard(dict(verdict='no',note='x',tell='The wrong one is in the basket.'),said)
        self.assertEqual((kind,told['outcome'],told['done']),('finish','partial','The wrong one is in the basket.'))
        # Nobody could tell and nothing backs it up, so it is not called done.
        # Told no, it may stand by its answer, but not win by arguing, and the person never hears of a reader.
        l=lane(('click','e2',''),('done','','Added it. The second reader is mistaken.'));l.refused=1;self.assertEqual(l.claim(),'Added it.')
        self.assertEqual(witness.unargued('The card reader is connected. Your second reading is 41.2.'),'The card reader is connected. Your second reading is 41.2.')
        # Told it can't be done, the person never hears that it was.
        l=lane(('click','e2',''),('done','','Added it.'));self.assertEqual(l.heard(dict(verdict='stuck',note='',tell='It is not in the basket: it is sold out.'),l.claim())[1]['done'],'It is not in the basket: it is sold out.')
        l=lane(('click','e2',''),('done','','Added it.'));self.assertEqual(l.heard(dict(verdict='stuck',note='Sold out.',tell=''),l.claim())[0],'continue')
        l=lane(('click','e2',''),('done','','Added it.'));self.assertEqual(l.heard(dict(verdict='unsure',note='',tell=''),l.claim())[1]['outcome'],'partial')

class WorkedOut(unittest.TestCase):
    def test_sums(self):
        for given,want in (('You owe ${=23.5+95+183+78.25+133}.','You owe $512.75.'),('{=3*(2+4)/5}','3.6'),('{=$1,200.50-200}','1,000.50'),('{=0.10+0.20}','0.30'),('{=2-5}','-3'),('{=7/3}','2.3333'),('no {sum} here','no {sum} here')):self.assertEqual(arithmetic.fill(given),want)
        for bad in ('{=5/0}','{=__import__("os")}','{=(1+2}','{=9**9}'):self.assertIsNone(arithmetic.fill(bad),bad)
        l=lane(('set','e9','{=1000+200.50}'));self.assertEqual(l.ran[0],'set "e9" to "1200.50", and it held that value')
    def test_not_on_this_screen_is_looked_for_elsewhere_once(self):
        for lost in ('I can’t tell how big the installer is from this screen.','The size isn’t shown here.','I don’t know when it ends.'):
            l=lane(('say','',lost),question=True);kind,told=l.judge();self.assertEqual(kind,'continue',lost);self.assertIn('files.find',told['note'])
            l.accept(dict(verb='say',on='',text=lost));l.end=('say',lost);self.assertEqual(l.judge()[0],'finish')
        self.assertEqual(lane(('say','','It ends on 28 February.'),question=True).judge()[0],'finish')
    def test_a_total_from_nowhere_is_sent_back_once(self):
        l=lane(('say','','The two come to $68 in total.'),question=True);kind,told=l.judge();self.assertEqual(kind,'continue');self.assertIn('{=',told['note'])
        self.assertEqual(lane(('say','','The two come to ${=39+28} in total.'),question=True).judge()[1]['done'],'The two come to $67 in total.')
        self.assertEqual(lane(('say','','Moss is $28 in total.'),question=True).judge()[0],'finish')
    def test_the_least_is_picked_by_the_program_and_never_from_made_up_values(self):
        l=lane(('click','least(e2=39, e4=28)',''));self.assertEqual(l.ran,['pressed Button "Add Moss"'])
        for made_up in ('least(e2=0)','least(e2=39)','least(e2=39, e4=12)','most(e2=39, e99=28)','least()'):
            l=lane(('click',made_up,''));self.assertEqual(l.ran,[],made_up);self.assertIn('Nothing was pressed',l.halt)
    def test_a_switch_is_set_never_flipped_blind(self):
        l=lane(('click','e1',''));self.assertEqual(l.ran,[]);self.assertIn('is on',l.halt)
        self.assertEqual(lane(('set','e1','true')).ran,['set Switch "Alerts" to "true", and it held that value'])
        l=lane(('click','e2',''),('click','e1',''));self.assertEqual(l.ran,['pressed Button "Add Fern"'])  # what came first still ran

LIST='Notes pid=1\n# window "To do"\ne70010 CheckBox "Ferns" = 0\ne70012 Button "Remove Ferns"\ne70013 CheckBox "Parcel" = 1\ne70015 Button "Remove Parcel"\ne70016 Button "Stop"'
class BeforeItIsTooLate(unittest.TestCase):
    """What can't be taken back is read by somebody else first."""
    def test_the_question_holds_the_steps_the_states_and_the_customs(self):
        asked=witness.beforehand('clear the done ones',LIST,[],[witness.told(dict(click='e70012'),LIST)],here='Dates are DD/MM/YYYY.')
        data=json.JSONDecoder().raw_decode(asked.partition('Data:\n')[2])[0]
        self.assertEqual(data['steps_about_to_run'],['1: press Button "Remove Ferns"']);self.assertIn('CheckBox "Ferns" is not ticked',data['screen_now']);self.assertIn('DD/MM',data['customs_here'])
    def test_only_a_full_answer_counts(self):
        row=lambda n,fits,why='':dict(step=n,shows='x',fits=fits,why=why)
        self.assertEqual(witness.misfits(dict(steps=[row(1,False,'It is not done.'),row(2,True)]),2),[(0,'It is not done.')])
        self.assertEqual(witness.misfits(json.dumps(dict(steps=[row(1,True)])),1),[])
        for bad in (None,'',{},dict(steps=[]),dict(steps=[row(2,True)]),dict(steps=[row(1,'yes')])):self.assertIsNone(witness.misfits(bad,1),bad)
    def test_a_form_is_said_to_be_sent_by_the_press_that_sent_it(self):
        ran=['set TextField "To" to "Peter", and it held that value','pressed Button "Make card"','pressed Button "No thanks"']
        self.assertIn('Make card',witness.went_in(ran,['TextField "To"'],['TextField "To"']))
    def test_a_form_that_has_gone_in_is_not_sent_again(self):
        view='e1 TextField "To"\ne2 PopUpButton "Greeting" = "Thank you"\ne3 Button "Make card"\ne4 Button "Close"'
        log=['set PopUpButton "Greeting" to "Congratulations", and it held that value','pressed Button "Make card"'];gone=dict([witness.sent_form(log,witness.lines(view),witness.lines(view))])
        press=dict(click='e3');again=lambda extra=():witness.sent_already(log+list(extra),press,view,gone)
        self.assertIn('already sent',again());self.assertIn('already sent',again(['set PopUpButton "Greeting" to "Congratulations", and it held that value']))
        self.assertEqual(again(['set PopUpButton "Greeting" to "Get well soon", and it held that value']),'');self.assertEqual(witness.sent_already(log,dict(click='e4'),view,gone),'');self.assertEqual(witness.sent_already(log,dict(key='return'),view,{}),'')
    def test_ending_something_unasked_is_noticed(self):
        import foreground
        for label,words,want in (('Stop','get the radio going',True),('Stop','stop the radio',False),('Play next','put the talk on',True),('Play next','play the next one',False),('Accept all','make a card',True),
                                 ('Accept all','accept the cookies',False),('Turn off','make it louder',True),('Listen live','get the radio going',False),('Clear history settings','open settings',False),('Endive soup','add soup',False)):
            self.assertEqual(bool(foreground.ending(dict(click='e1'),{'e1':('Button',label)},words)),want,(label,words))
        self.assertIsNone(foreground.ending(dict(click='e1'),{'e1':('Button','Back to all people')},'add a daughter'))
        self.assertEqual(foreground.ending(dict(click='e1'),{'e1':('Button','Delete all')},'delete this one'),'Delete all')
        self.assertEqual(foreground.ending(dict(click='e1'),{'e1':('Button','Pause all boxes')},'no veg on friday'),'Pause all boxes')
        people='e1 Toggle \"5 stars for Mrs Maureen Halloran\"\ne2 Toggle \"5 stars for Mrs Denise Halloran\"'
        self.assertIn('Ambiguous person target',foreground.ambiguous_person(people,'e2','put Mrs Halloran up to five stars'))
        self.assertEqual(foreground.ambiguous_person(people,'e2','put Mrs Denise Halloran up to five stars'),'')
class FirstLook(unittest.TestCase):
    def test_what_it_started_from_is_the_first_read_of_the_app(self):
        l=live.Live('','');l.record('open',dict(app='Notes'),True,LIST);self.assertEqual(l.before,LIST)
        l=live.Live('Shop','Shop pid=1\n# window "Shop"\ne1 Button "Buy"');l.record('open',dict(app='Notes'),True,LIST);self.assertIn('Shop',l.before)
HANDIN='Classroom pid=1\n# window "My work"\ne1 Heading "To hand in"\ne2 Heading "Rivers essay"\ne3 StaticText = "Due Monday."\ne4 Button "Hand in"\ne5 Heading "Poem draft"\ne6 StaticText = "Due Friday."\ne7 Button "Hand in"\ne8 StaticText "Do you smoke?"\ne9 RadioButton "Yes" = 0\ne10 StaticText "Yes"\ne11 RadioButton "No" = 1\ne12 StaticText "No"\ne13 StaticText "Any falls?"\ne14 RadioButton "Yes" = 1\ne15 StaticText "Yes"\ne16 RadioButton "No" = 0\ne17 Button "Finish"'
class Alike(unittest.TestCase):
    """Buttons that say the same are told apart by what stands beside them."""
    def test_each_is_named_by_its_place(self):
        shown=witness.beside(witness.readable(HANDIN)).splitlines()
        self.assertIn('Rivers essay',shown[5]);self.assertIn('Poem draft',shown[8]);self.assertNotIn('Rivers',shown[8]);self.assertEqual([('smoke' in x,'falls' in x) for x in (shown[10],shown[12],shown[15],shown[17])],[(True,False)]*2+[(False,True)]*2)
        self.assertEqual((witness.place(HANDIN,'e7'),witness.place(HANDIN,'e14'),witness.place(HANDIN,'e17')),('Poem draft','Any falls?',''))
        self.assertEqual(shown[-1],'e17 Button "Finish"');self.assertEqual(shown[10],'e9 RadioButton "Yes" is not ticked (beside “Do you smoke?”)')
        self.assertEqual(witness.told(dict(click='e7'),HANDIN),'pressed Button "Hand in" (beside “Poem draft Due Friday.”)');self.assertEqual(witness.told(dict(click='e14'),HANDIN),'pressed RadioButton "Yes" (beside “Any falls?”)')
    def test_the_wrong_twin_is_never_pressed(self):
        def on(x):
            l=live.Live('Classroom',HANDIN);l.accept(dict(verb='click',on=x,text=''));return l.lines[0]
        self.assertEqual(on('e7 Hand in, Poem draft'),('step',dict(click='e7')));self.assertEqual(on('e7 Hand in'),('step',dict(click='e7')));self.assertEqual(on('e4 Hand in (beside “Poem draft”)')[0],'bad')
    def test_their_words_choose_between_twins(self):
        def on(x,asked):
            l=live.Live('Classroom',HANDIN);l.typed=asked;l.accept(dict(verb='click',on=x,text=''));return l.lines[0]
        for x in ('e4','e4 Hand in'):
            l=live.Live('Classroom',HANDIN);l.typed='hand in my poem draft';l.accept(dict(verb='click',on=x,text=''));self.assertEqual((l.lines[0],l.doubtful),(('step',dict(click='e4')),{'e4'})) # somebody else looks first
        self.assertEqual(on('e4 Hand in, Rivers essay','hand in my poem draft'),('step',dict(click='e4'))) # it says which it means
        self.assertEqual(on('e4','hand in my rivers essay'),('step',dict(click='e4')));self.assertEqual(on('e4','hand it in'),('step',dict(click='e4')));self.assertEqual(on('e17','finish the poem'),('step',dict(click='e17')))
class Sliders(unittest.TestCase):
    def test_it_says_where_a_slider_really_stopped(self):
        step=dict(set='e6',value='5');was='e6 Slider "Volume" = "20" [0..100]'
        self.assertIn('to "4.207", the nearest it goes to 5',witness.told(step,was,'e6 Slider "Volume" = "4.207049802536481" [0..100]'))
        for now in ('e6 Slider "Volume" = "5" [0..100]','e6 Slider "Volume" = "5.0" [0..100]',''):self.assertIn('held that value',witness.told(step,was,now))
class Promises(unittest.TestCase):
    def test_work_that_is_only_announced_is_done_first(self):
        import live
        for said,again in (("The installed sizes aren't on this screen yet, so I'm checking each one.",True),("Let me open it",True),("Your bill is $5.",False),("I'm going to need your password. Please sign in.",False),("Shall I open it?",False)):
            lane=live.Live('Mail','# window "Mail"');self.assertEqual(bool(lane.empty_promise(dict(done=said))[1]),again,said)
            self.assertIsNone(lane.empty_promise(dict(done=said))[1])
    def test_nobody_is_promised_what_nothing_will_do(self):
        l=live.Live('Timer','Timer pid=1\n# window "Timer"\ne1 Button "Start"');done=dict(outcome='verified',done='The timer is running. I’ll let you know when it’s up.')
        kept,first=l.empty_promise(done);self.assertIn('screen.tell',first['note']);kept,first=l.empty_promise(done);self.assertIsNone(first);self.assertTrue(kept['done'].startswith('The timer is running. I can’t watch it'))
        l=live.Live('Timer','');l.reports=True;self.assertEqual(l.empty_promise(done),(done,None))
        for hollow in ('You’re on the list. I’ll keep watching for a place.','Done. I’ll let you know if a place opens up.','I will keep an eye on it.'):self.assertIsNotNone(live.Live('T','').empty_promise(dict(done=hollow))[1],hollow)
        for fine in ('Sign in yourself, and I’ll tell you your balance once you have.','Started the timer.','I’ll leave the rest alone.','Tell me the number and I’ll finish it.','They will let you know if a place opens up.','I’ll tell you more if you want.'):self.assertIsNone(live.Live('T','').empty_promise(dict(done=fine))[1],fine)
class WhatTheReaderSees(unittest.TestCase):
    def test_values_are_those_that_went_in_and_earlier_screens_are_kept(self):
        before='e1 CheckBox "Gift bag" = 1\ne2 Button "Place order"';steps=['set CheckBox "Gift bag" to "false", and it held that value','pressed Button "Place order"']
        data=json.JSONDecoder().raw_decode(witness.question('no extras','Done.',before,'e3 StaticText "Thank you"',steps,trail=[dict(after='pressed Button "7 March"',showed=['StaticText "Lunch"'])]).partition('Data:\n')[2])[0]
        self.assertIn('was then set to "false"',data['no_longer_on_screen']);self.assertNotIn('is ticked',data['no_longer_on_screen']);self.assertEqual(data['what_each_step_brought_up'][0]['showed'],['StaticText "Lunch"'])
class TheirWords(unittest.TestCase):
    def test_english_is_taken_for_english(self):
        import random;sys.path.insert(0,str(Path(__file__).parent/'exam'));import tasks
        for name,(make,_) in tasks.TASKS.items():
            for seed in range(6):
                for say in make(random.Random(f'{seed}/{name}'))['say']:self.assertFalse(live.foreign('In Quillo, '+say),say);self.assertFalse(live.foreign(say),say)
        for say in ('mis descargas son un desastre, ponlas en carpetas por favor','mera downloads folder bahut messy hai, sab files ko folders mein daal do','wo ist mein lebenslauf von letztem jahr','wie viel uhr ist es in new york','où sont mes photos de vacances','non sento niente dal computer, aiutami',
                    'quero ver as fotos do meu neto','打印机不工作了请帮忙','मेरी फ़ाइलें कहाँ हैं','أين صور العائلة من فضلك','где мои фотографии с отпуска','pakibuksan ang mga larawan ng apo ko'):self.assertTrue(live.foreign(say),say)
    def test_a_result_is_told_in_the_language_they_used(self):
        l=live.Live('Notes',LIST);done=dict(outcome='verified',done='Sorted your files into folders.')
        self.assertEqual(l.in_their_words(done),(done,None));l.foreign=True
        kept,ask=l.in_their_words(done);self.assertIn('Sorted your files',ask);l.end=('say','Ordené tus archivos en carpetas.');self.assertEqual(l.in_their_words({})[0],dict(outcome='verified',done='Ordené tus archivos en carpetas.'))
        l.end=('say','I could not do it for you.');self.assertEqual(l.in_their_words({})[0],done);l.end=('look','');self.assertEqual(l.in_their_words({})[0],done)
class RightControl(unittest.TestCase):
    def on(self,verb,on):
        l=live.Live('Notes',LIST);l.accept(dict(verb=verb,on=on,text=''));return l.lines[0]
    def test_a_name_that_does_not_match_its_number_is_never_pressed(self):
        self.assertEqual(self.on('click','e70016 Stop'),('step',dict(click='e70016')));self.assertEqual(self.on('click','e70015 "Remove Parcel"'),('step',dict(click='e70015')))
        self.assertEqual(self.on('click','e70012 Remove Parcel')[0],'bad');self.assertEqual(self.on('click','Remove Parcel'),('step',dict(click='Remove Parcel')))
    def test_a_shortened_number_is_the_only_one_it_can_be(self):
        self.assertEqual(self.on('click','e16 Stop'),('step',dict(click='e70016')));self.assertEqual(self.on('click','e99'),('step',dict(click='e99')))
    def test_a_price_stands_for_the_button_beside_it(self):
        l=live.Live('Shop','Shop pid=1\ne1 StaticText = "$39"\ne2 Button "Add Fern"\ne3 StaticText = "$28"\ne4 Button "Add Moss"');l.accept(dict(verb='click',on='least(e1=39, e3=28)',text=''));self.assertEqual(l.lines[0],('step',dict(click='e4')))
    def test_not_here_is_looked_into(self):
        l=live.Live('Notes',LIST,question=True);l.accept(dict(verb='say',on='',text='Moss is not on the list.'));self.assertEqual(l.claim(),'Moss is not on the list.')
        self.assertEqual(l.heard(dict(verdict='no',note='Press Next.',tell=''),l.claim())[0],'continue');self.assertEqual(l.heard(dict(verdict='yes',note='',tell=''),'x')[1]['outcome'],'answer')
        l=live.Live('Notes',LIST,question=True);l.accept(dict(verb='say',on='',text='Parcel is done.'));self.assertIsNone(l.claim())
class NothingLost(unittest.TestCase):
    """What would end or lose something they never spoke of is looked at by someone else first."""
    VIEW='e1 TextField "Phone" = "0491 570 156"\ne2 TextField "Town"\ne3 TextArea "List" = "Milk⏎Call Jo⏎Bins"\ne4 Button "close window"\ne5 Button "Close advert"\ne6 TextField "Search" = "ham"'
    def ends(self,step,words):
        import foreground
        return foreground.ending(step,dict(e4=('Button','close window'),e5=('Button','Close advert')),words,self.VIEW)
    def test_a_heading_opens_without_a_second_look(self):
        import foreground
        ends=lambda label:foreground.ending(dict(click='e1'),dict(e1=('Button',label)),'what would a service and new brakes come to?')
        for label in ('Brakes','Wheels and tyres','Courtesy cars','Saturday visits','Care Plan'):self.assertIsNone(ends(label),label)
        for label in ('Install Virtual machines','Send reply','+ Oil change','Turn off alerts'):self.assertEqual(ends(label),label)
    def test_a_list_that_goes_on_is_said_to(self):
        page='e1 StaticText = "Showing 8 of 22 items"\ne2 Button "Show more items"'
        self.assertIn('Showing 8 of 22 items',witness.goes_on(page));self.assertIn('Show more items',witness.goes_on(page))
        self.assertIn('measured_by_flick',witness.beforehand('the 300 g pack',page,[],['pressed Button "Save"']))
        cut='e1 StaticText = "Showing 6 of 18. Type to find the rest."\ne2 TextField "Find an item"';self.assertIn('“Find an item” finds the rest',witness.goes_on(cut));self.assertEqual(witness.goes_on(cut.replace('6 of 18','18 of 18')),'')
        self.assertIn('1-5 of 17',witness.goes_on('# rows 1-5 of 17 in view (state with find searches all)\ne1 Row "Log 444"'))
        groups='e1 Button[r1,c1] "Neighbours" (expanded)\ne2 Row[r2] "Daniel Marsh | 1 seat"\ne3 Button[r3,c1] "Rowing club"\ne4 Button "Save"'
        self.assertIn('“Rowing club” is shut',witness.goes_on(groups,'give daniel marsh from the rowing club 4 stars'));self.assertEqual(witness.goes_on(groups,'give daniel marsh next door 4 stars and save'),'')
        for other in ('e2 Button "Next month"','e2 Button "Show details"','e1 StaticText = "Step 1 of 4"\ne2 Button "Next"','e2 Button "Show more items" (disabled)','e2 Button "Show password"'):self.assertEqual(witness.goes_on(other),'',other)
    def test_collapsed_sections_as_reported_by_cu3(self):
        page='e70110 Button "Appointments" closed\ne70111 Button "Team" open\ne70112 DisclosureTriangle "Night shifts" closed *focused'
        self.assertEqual(witness.closed(page,'when is my appointment?'),['Appointments'])
        self.assertEqual(witness.closed(page,'show night shifts'),['Night shifts'])
        self.assertEqual(witness.closed(page,'who is on the team?'),[])
        self.assertEqual(witness.closed(page,'change my appointment book'),['Appointments'])
        self.assertEqual(witness.closed(page,'what is a reappointment?'),[])
        self.assertEqual(witness.closed('e70111 Button "Groups" closed','which group am i in?'),['Groups'])
        for other in ('e1 Button "Groups" closed (disabled)','e2 Button "Groups" open','e3 Button "Groups"','e4 Button "Delete groups" closed','e5 TextField "Groups" = "closed"'):
            self.assertEqual(witness.closed(other,'delete groups'),[],other)

    def test_web_buttons_arent_all_unread_sections(self):
        page='e1 Button "Back" closed\ne2 Button "Home" closed\ne3 Button "Next" closed\ne4 Button "Close" closed\ne5 Button "Invoices" closed\ne6 Heading "Invoices"\ne7 Button "Search" closed'
        self.assertEqual(witness.closed(page,'search invoices back home, then close the next one'),[])

    def test_a_question_opens_the_page_called_what_it_is_about(self):
        view='# window "Bank"\ne70010 Button "Payments"\ne70012 Button "Loans"\ne70013 Link "Cards"\ne70014 Heading "Your accounts"'
        l=lane(('say','','At 6% a year it is about $580 more.'),view=view,words='how much more would a 9000 car loan cost over 5 years than over 3?',question=True)
        kind,told=l.judge();self.assertEqual(kind,'continue');self.assertIn('“Loans”',told['note'])
        # Said again after another look, it stands. Nothing here is a hidden part of the page, so it is no fact for a checker.
        self.assertEqual(witness.closed(view,'a car loan'),[]);self.assertNotIn('Loans',witness.goes_on(view,'a car loan'))
        for words in ('what is the weather like?','which card game is best?'):self.assertNotIn('Loans',witness.places(view,words))
        self.assertEqual(witness.places('e1 Button "Delete loans"\ne2 Button "Loans" (disabled)\ne3 Button "Loans" open','a car loan'),[])
    def test_what_a_page_can_still_show_is_shown_before_they_are_asked(self):
        view='e1 Toggle "Show owner" = "0"\ne2 Toggle "Show prices" = "1"\ne3 CheckBox "Show notifications" = 0\ne4 Switch "Wi-Fi" = "0"\ne5 CheckBox "Show hidden notes" = "0" (disabled)\ne6 Button "Bay 4"'
        self.assertEqual(witness.hidden(view),['Show owner'])
        self.assertEqual(witness.hidden('e70011 Toggle "Show relationship" is off\ne70012 Toggle "Show needs" is on\ne9 CheckBox "Include archived" = 0'),['Show relationship','Include archived'])
        # Showing a password, or changing how the computer itself looks, is never a way of reading more.
        self.assertEqual(witness.hidden('e1 CheckBox "Show password" = "0"\ne2 Toggle "Show battery percentage" = "0"\ne3 Toggle "Show clock in menu bar" = "0"'),[])
        l=lane(('ask','','Which bay is Priya’s?'),view=view,words='move Priya’s van to bay 6')
        kind,told=l.judge();self.assertEqual(kind,'continue');self.assertIn('“Show owner” is off',told['note'])
        self.assertNotIn('Show owner',str(lane(('ask','','Which bay is Priya’s?'),view=view.replace('"Show owner" = "0"','"Show owner" = "1"'),words='move Priya’s van to bay 6').judge()))
    def test_the_checker_is_told_to_answer_at_once(self):
        self.assertTrue(witness.question('a','b','c','d').endswith(witness.NOW));self.assertTrue(witness.beforehand('a','b',[],['pressed Button "Save"']).endswith(witness.NOW))
        # Asking for the thinking itself is refused by some models, and the check with it.
        self.assertNotRegex(witness.ASK+witness.BEFORE+witness.NOW,r'(?i)step by step|your (?:thinking|reasoning)|work it out inside')
    def test_questions_use_a_named_closed_section_before_an_estimate(self):
        view='# window "Diary"\ne70010 Button "Bookings" closed\ne70011 Button "Opening hours" closed'
        l=lane(('say','','For example, a visit might last half an hour.'),view=view,words='How long is my booking?',question=True)
        kind,told=l.judge()
        self.assertEqual(kind,'continue')
        self.assertIn('Bookings',told['note'])
        self.assertNotIn('Opening hours',told['note'])
        self.assertFalse(l.ran)
        self.assertEqual(lane(('say','','The shop closes at noon.'),view=view,words='When does the shop close?',question=True).judge()[0],'finish')

    def test_what_is_nearest_is_looked_at_while_a_list_goes_on(self):
        import foreground
        stars='e1 StaticText = "Ada, card"\ne2 Toggle "5 stars" is off\ne3 StaticText = "Ben, parcel"\ne4 Toggle "5 stars" is off\ne5 Toggle "Dark mode" is off'
        more=stars+'\ne6 StaticText = "Showing 2 of 9 messages"\ne7 Button "Show older messages"';seen=dict(e2=('Toggle','5 stars'),e5=('Toggle','Dark mode'))
        asks=lambda on,view:foreground.ending(dict(set=on,value='true'),seen,'5 stars for the one where ada sings, and dark mode',view)
        self.assertIsNone(asks('e2',stars));self.assertEqual(asks('e2',more),'5 stars');self.assertIsNone(asks('e5',more))
    def test_a_long_wait_stands_alone(self):
        import live
        lane=live.Live('Mail','# window "Mail"\ne1 Button "Send"\ne2 Button "Find"');lane.view=lane.before;lane.begin()
        lane.feed('{"do":[{"verb":"click","on":"e2","text":""},{"verb":"wait","on":"","text":"2500"},{"verb":"click","on":"e1","text":""},{"verb":"look","on":"","text":""}]}');lane.finish()
        ran=[]
        while (call:=lane.next()):ran.append(call[1]['steps'])
        self.assertEqual(ran,[[dict(click='e2')],[dict(wait=2500)],[dict(click='e1')]])
    def test_a_spot_is_judged_by_what_lies_under_it(self):
        import foreground;seen={(10,20):('Button','Close window')}
        self.assertEqual(foreground.ending(dict(click=[10,20]),seen,'book the tuesday one'),'Close window')
        for step in (dict(click=[1,2]),dict(double_click=[1,2]),dict(right_click=[1,2]),dict(hover=[1,2]),dict(scroll=[1,2],dy=3),dict(drag=[[1,2],[3,4]])):self.assertIsNone(foreground.ending(step,seen,'book the tuesday one'),step)
    def test_emptying_a_field(self):
        self.assertIn('Phone',self.ends(dict(set='e1',value=''),'ive moved to 4 Elm Road'));self.assertIsNone(self.ends(dict(set='e1',value=''),'take my phone number off'))
        for step in (dict(set='e1',value='0400 000 000'),dict(set='e2',value=''),dict(set='e6',value='')):self.assertIsNone(self.ends(step,'ive moved to 4 Elm Road'))
    def test_what_commits_them_is_looked_at_even_when_asked_for(self):
        import foreground
        ends=lambda label,role='Button':foreground.ending(dict(click='e1'),dict(e1=(role,label)),'book the tuesday one and print it')
        for l in ('Book','Book this day','Print','Place order','Accept','Register now','Finish'):self.assertEqual(ends(l),l)
        for l in ('Booking history','Order details','Print preview','Next month','Save','Bookmark this','Callum','Printer'):self.assertIsNone(ends(l),l)
        self.assertIsNone(ends('Order number','TextField'))
    def test_shutting_the_window_they_are_in(self):
        for step in (dict(click='e4'),dict(key='cmd+w'),dict(menu='File > Close Window')):self.assertTrue(self.ends(step,'make that warning go away'));self.assertIsNone(self.ends(step,'close this'))
        self.assertIsNone(self.ends(dict(click='e5'),'make that warning go away'))
    def test_what_it_said_at_first_is_not_forgotten(self):
        data=json.JSONDecoder().raw_decode(witness.question('ive moved','Done',self.VIEW,self.VIEW.replace(' = "0491 570 156"',''),['set TextField "Phone" to "", and it held that value']).partition('Data:\n')[2])[0]
        self.assertIn('0491 570 156',data['no_longer_on_screen']);self.assertNotIn('left the screen',data['no_longer_on_screen'])
    def test_a_button_is_pressed_rather_than_described(self):
        view='App pid=1\ne1 StaticText "This page has moved"\ne2 Button "Go to the new page"\ne3 Button "Sign in to continue"'
        def said(text,ask='when do the bins go'):
            l=live.Live('Page',view,question=True);l.hear(ask);l.accept(dict(verb='say',on='',text=text));return l.left_to_them(text)
        self.assertEqual(said('Press “Go to the new page” to see it.'),'Go to the new page');self.assertEqual(said('This page has moved.'),'');self.assertEqual(said('Use “Sign in to continue” first.'),'')
        self.assertEqual(said('It opens the bins page.','what does go to the new page do'),'')

class LooseQuotesTests(unittest.TestCase):
    def test_a_reader_who_quotes_the_screen_is_still_understood(self):
        said='```json\n{"wanted":"1. Play it","shows":"Heading "Dr Menon" is there, and "Playing" too","verdict":"no","note":"Press "Play" beside Dr Menon","tell":""}\n```'
        self.assertEqual(witness.verdict(said),dict(verdict='no',note='Press "Play" beside Dr Menon',tell=''))
        self.assertEqual(witness.misfits('{"wanted":"x","steps":[{"step":1,"shows":"Button "Send", for Bill","why":"","fits":true}]}',1),[])
        self.assertIsNone(witness.verdict('{"wanted":"cut sho'))

class SeveralAlikeTests(unittest.TestCase):
    """A press that could be done to the wrong one of several is looked at first, whatever the button is called."""
    VIEW='# window "Hall"\ne1 StaticText = "Signed in as Ana Rey"\ne2 StaticText "Ben Lund"\ne3 Button "Take off the list"\ne4 StaticText "Ana Rey"\ne5 Button "Take off the list"\ne6 Button "Open"\ne7 Button "Open"\ne8 Button "Cancel the stall"'
    def test_only_a_choice_that_matters(self):
        self.assertEqual([witness.one_of_several(self.VIEW,f'e{n}') for n in (3,5,6,8)],[True,True,False,False])
        self.assertEqual(witness.place(self.VIEW,'e5'),'Ana Rey')
        import foreground
        seen={'e5':('Button','Take off the list'),'e6':('Button','Open')}
        self.assertEqual([foreground.ending(dict(click=e),seen,'take me off this list',self.VIEW) for e in ('e5','e6')],['Take off the list',None])

class WrongTab(unittest.TestCase):
    """The same seat, on another day's tab."""
    VIEW='# window "Page"\ne1 TabGroup "Bookings by day"\ne2 RadioButton "Friday" is ticked *selected\ne3 RadioButton "Saturday" is not ticked\ne4 RadioButton "Past visits" is not ticked\ne5 Heading "Friday 1 January"\ne6 PopUpButton "Seat F7" = "Adult"\ne7 Button "Save"'
    STEPS=[dict(set='e6',value='Child'),dict(click='e7')]
    def test_the_tab_they_named_comes_first(self):
        for said in ('change seat F7 to a child ticket on Saturday','seat F7 to child on saterday and save it'):self.assertEqual(witness.unopened(said,self.VIEW,self.STEPS),('Saturday','Friday'))
    def test_nothing_is_held_up_when_it_is_opened_open_or_not_meant(self):
        self.assertIsNone(witness.unopened('seat F7 on Saturday',self.VIEW,[dict(click='e3')]+self.STEPS))
        self.assertIsNone(witness.unopened('seat F7 on Saturday',self.VIEW,self.STEPS,['Pressing “Saturday” in Page']))
        self.assertIsNone(witness.unopened('seat F7 to child on friday, not the saturday one',self.VIEW,self.STEPS))
        self.assertIsNone(witness.unopened('seat F7 to child',self.VIEW,self.STEPS))
        dated=self.VIEW.replace('"Saturday"','"Saturday 3 January"').replace('"Friday"','"Friday 2 January"')
        self.assertEqual(witness.unopened('change seat F7 to a child ticket on Saturday',dated,self.STEPS),('Saturday 3 January','Friday 2 January'))
        self.assertIsNone(witness.unopened('once a week, not every day',self.VIEW.replace('TabGroup','Group'),self.STEPS))

class OnlyShows(unittest.TestCase):
    """A press that only shows something is not worth a second look, whatever it is called."""
    VIEW='e1 TabGroup "Sections"\ne2 RadioButton "Questions" is ticked *selected\ne3 RadioButton "Schedule" is not ticked\ne4 Heading "Questions"\ne5 Button "Schedule"\ne6 Toggle "Sunday 3 January 2027" is off\ne7 Toggle "Send me offers" is off'
    SEEN={'e2':('RadioButton','Questions'),'e3':('RadioButton','Schedule'),'e5':('Button','Schedule'),'e6':('Toggle','Sunday 3 January 2027'),'e7':('Toggle','Send me offers')}
    def test_tabs_and_days_run_and_the_rest_is_looked_at(self):
        import foreground
        for day in ('Sunday 3 January 2027','3 May','Jan 3, 2027, selected'):self.assertTrue(foreground.a_day(day),day)
        for no in ('Delete 3 January 2027','Remind me on 3 May','Market 3','Sunday'):self.assertFalse(foreground.a_day(no),no)
        end=lambda s:foreground.ending(s,self.SEEN,'have it open a week from today, then publish it',self.VIEW)
        self.assertIsNone(end(dict(click='e3')));self.assertIsNone(end(dict(set='e6',value='true')))
        self.assertEqual(end(dict(click='e5')),'Schedule');self.assertEqual(end(dict(set='e7',value='true')),'Send me offers')
        self.assertEqual([foreground.a_tab(self.VIEW,e) for e in ('e2','e3','e5','e6',None)],[True,True,False,False,False])

class Decided(unittest.TestCase):
    BEFORE='# window "Records"\ne1 Heading "Basket"\ne2 StaticText = "Vaccination certificate £2.00"\ne3 Button "Send request"'
    def box(self,*lines):return self.BEFORE+'\n'+'\n'.join(lines)
    def test_another_that_their_words_fit_just_as_well_is_noticed(self):
        view='e1 Button "Move Lunch menu up"\ne2 Button "Move Dinner menu up"\ne3 Button "Move Pool rules up"\ne4 Button "Move Lunch menu down"'
        self.assertEqual(witness.twin(view,'e1','move the menu to the top')[0],'Move Dinner menu up')
        for words in ('move the lunch menu to the top','move the dinner menu up','move the pool rules up'):self.assertIsNone(witness.twin(view,'e1',words),words)
        self.assertIsNone(witness.twin(view,'e3','move the menu to the top'))
        days='e1 Button "Rate Statistics lecture, Saturday 26 December 2026"\ne2 Button "Rate Statistics lecture, Friday 25 December 2026"\ne3 Button "Change driver for duty 101"\ne4 Button "Change driver for duty 102"'
        self.assertIsNone(witness.twin(days,'e1','rate yesterday’s statistics lecture'));self.assertIsNone(witness.twin(days,'e3','change the driver for the Wednesday duty'))
        read='Row "Guest room, garden side | Evening | Every day"'
        self.assertEqual(witness.namesake('Edit Saturday warm-up, Guest room, street side',read,'the Saturday warm-up in the guest room'),('Guest room, street side','Guest room, garden side'))
        self.assertIsNone(witness.namesake('Edit Saturday warm-up, Guest room, street side',read,'the Saturday warm-up in the street side guest room'))
        self.assertEqual(witness.namesake('Edit Guest room, street side',read,'the guest room'),('Guest room, street side','Guest room, garden side'))
        self.assertIsNone(witness.namesake('Edit Saturday warm-up, Guest room, street side','Row "Kitchen | Evening"','the Saturday warm-up in the guest room'))
    def test_a_press_on_what_they_never_named_is_looked_at(self):
        import foreground
        for label,words in (('Move Luggage form up','move the menu to the top'),('Start recording','find the recording called choir and label it')):self.assertTrue(foreground.stranger(label,words),label)
        for label,words in (('Move Lunch menu up','move the menu to the top'),('Start recording','start a new recording'),('Remove Tent pegs','take the tent peg off'),('Save changes','rename it'),('Mark as done','finish it')):self.assertFalse(foreground.stranger(label,words),label)
    def test_a_job_of_many_parts_is_looked_over_once_as_a_whole(self):
        import live
        page=lambda n:f'# window "Beds"\ne1 TabGroup "Bed"\ne2 RadioButton "One" is ticked\ne3 RadioButton "Two" is not ticked\ne4 Heading "Bed {n}"\n'+'\n'.join(f'e{10+i} Toggle "Grow {n}{i}" is off' for i in range(9))
        l=live.Live('Garden',page(1));l.begin()
        for n in (1,2):
            l.view=page(n);l.record('act',dict(app='Garden',steps=[dict(set=f'e{10+i}',value='true') for i in range(7)]),True,page(n).replace('is off','is on'))
            self.assertEqual(l.many(),n==2)
        l.view=page(2);l.record('act',dict(app='Garden',steps=[dict(click='e2')]),True,page(1))
        self.assertEqual([len(v['did']) for v in l.bulk.values()],[7,7]);self.assertIn('Toggle "Grow 18" is off',list(l.bulk.values())[0]['stood'])
        self.assertIn('Grow 16',witness.bulk('turn them on',l.bulk))
        self.assertEqual(witness.slips('{"slips":[]}'),[]);self.assertIsNone(witness.slips('{"slips":[{}]}'));self.assertIsNone(witness.slips('fine'))
        self.assertEqual(witness.slips('{"slips":[{"page":"Bed 1","item":"Pea","wrong":"on","right":"off"}]}'),['“Pea” on Bed 1: on. It has to be: off'])
    def test_switches_under_show_say_what_else_there_is(self):
        view='e1 Toolbar "Show on the sheet"\ne2 StaticText = "Show: "\ne3 Toggle "Linen" = "0"\ne4 Toggle "Notes" = "1"\ne5 Toggle "Hide finished" = "0"\ne6 Heading "Today"\ne7 Toggle "Finished" = "0"'
        self.assertEqual(witness.hidden(view),['Linen'])
        self.assertEqual(witness.hidden(view.replace('Show','Mark')),[])
    def test_the_pages_own_are_you_sure_is_the_same_decision(self):
        now=self.box('e9 Group "Send this request?"','e10 StaticText = "It goes to the front desk."','e11 Button "Yes, send request"')
        self.assertTrue(witness.same_decision('Send request',self.BEFORE,'Yes, send request',now))
        self.assertTrue(witness.same_decision('Delete Fern',self.BEFORE,'Delete Fern',self.box('e9 Heading "Delete Fern?"','e11 Button "Delete Fern"')))
        self.assertTrue(witness.same_decision('Delete Fern',self.BEFORE,'Yes',self.box('e9 Heading "Delete Fern?"','e11 Button "Yes"')))
    def test_anything_new_is_asked_about(self):
        sent=lambda *l:witness.same_decision('Send request',self.BEFORE,'Yes, send request',self.box(*l,'e11 Button "Yes, send request"'))
        self.assertFalse(sent('e9 Group "Send this request?"','e10 StaticText = "£45.00 goes on your bill."'))
        self.assertFalse(sent('e9 Group "Send this request?"','e10 StaticText = "All your other requests are sent too."'))
        # No box came up, another action, or money.
        self.assertFalse(sent())
        everywhere=self.BEFORE+'\ne30 StaticText "All 12 rooms, charges and fees"'
        for more in ('Send all requests?','Send 12 requests?'):self.assertFalse(witness.same_decision('Send request',everywhere,'Yes, send request',self.box('e9 Group "'+more+'"','e11 Button "Yes, send request"')))
        self.assertFalse(witness.same_decision('Send request',self.BEFORE,'Delete request',self.box('e9 Group "Sure?"','e11 Button "Delete request"')))
        self.assertFalse(witness.same_decision('Place order',self.BEFORE,'Yes, place order',self.box('e9 Group "Place this order?"','e11 Button "Yes, place order"')))
        self.assertFalse(witness.same_decision('',self.BEFORE,'Yes',self.box('e9 Group "Sure?"')))

if __name__=='__main__':unittest.main()
