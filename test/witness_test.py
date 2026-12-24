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
        self.assertIn('is off',witness.readable('e9 CheckBox "Offers" = 0'));self.assertEqual(witness.readable('e9 TextField "Count" = "1"'),'e9 TextField "Count" = "1"')
    def test_only_a_usable_answer_counts(self):
        for bad in (None,'','yes','{"verdict":"maybe"}','{"verdict":',[]):self.assertIsNone(witness.verdict(bad))
        self.assertEqual(witness.verdict('Here: {"verdict":"no","note":" Set  it. ","tell":""} ok'),dict(verdict='no',note='Set it.',tell=''))
    def test_a_form_that_went_through_is_told_from_one_that_was_refused(self):
        blank=['TextField "To"','PopUpButton "Kind" = "Plain"'];steps=['set TextField "To" to "Priya", and it held that value','set PopUpButton "Kind" to "Gold", and it held that value','pressed Button "Make"']
        sent=witness.went_in(steps,blank,blank);self.assertIn('"Kind" = "Gold"',sent);self.assertIn('Button "Make"',sent)
        self.assertEqual(witness.went_in(steps,blank,['TextField "To" = "Priya"','PopUpButton "Kind" = "Gold"']),'')  # still filled in
        self.assertEqual(witness.went_in(steps[:2],blank,blank),'')                                                    # nothing was pressed
        self.assertEqual(witness.went_in(steps,blank,['StaticText "Thanks"']),'')                                      # another page
    def test_the_question_carries_the_request_and_what_changed_as_data(self):
        asked=witness.question('turn alerts off','Turned off.',PAGE,PAGE.replace('= "1"','= "0"'),['set it'],['# change: none'])
        data=json.loads(asked.partition('Data:\n')[2]);self.assertEqual((data['person_asked'],data['new_on_screen'],data['no_longer_on_screen']),('turn alerts off','Switch "Alerts" is off','Switch "Alerts" is on'))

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
        self.assertEqual(l.heard(dict(verdict='stuck',note='',tell=''),said)[1]['outcome'],'partial')
        kind,told=l.heard(dict(verdict='no',note='Moss is cheaper.',tell=''),said);self.assertEqual(kind,'continue');self.assertIn('Moss is cheaper.',told['note']);self.assertIn('Never repeat a step that sends',told['note'])
        for _ in range(3):kind,told=l.heard(dict(verdict='no',note='x',tell='The wrong one is in the basket.'),said)
        self.assertEqual((kind,told['outcome'],told['done']),('finish','partial','The wrong one is in the basket.'))
        # Nobody could tell and nothing backs it up, so it is not called done.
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
