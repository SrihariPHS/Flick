"""Pure checks for the live lane. No provider, no desktop."""
import json, sys, unittest
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import live
import foreground

def lane(before='',**kw):
    l=live.Live('App',before,**kw);l.begin();return l
def step(l,text='',ok=True,**kw):
    tool,args=l.next(**kw);l.record(tool,args,ok,text);return args

class StreamTests(unittest.TestCase):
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

class SafetyTests(unittest.TestCase):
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
    def test_words_instead_of_work_are_pushed_back_once(self):
        for words,want in (('umm just do this','continue'),('can you sort that out','continue'),('have it go through these','continue'),('do i need this','finish'),('whats 12 percent of 250','finish'),('is this right?','finish')):
            l=lane(question=bool(live.QUESTION.search(words)));l.accept(dict(verb='say',on='',text='Please specify.'));l.writing=False
            self.assertEqual(l.judge()[0],want,words)
            l.begin();l.accept(dict(verb='say',on='',text='Hello.'));l.writing=False;self.assertEqual(l.judge()[0],'finish')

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
        l.pictured=True;verdict,data=self.claim(l);self.assertEqual((verdict,data['outcome']),('finish','observed'))
    def test_a_picture_never_settles_a_risky_request(self):
        l=lane('x',risky=True);l.acted=l.pictured=True;l.view='x';self.assertEqual(self.claim(l)[0],'continue');self.assertIsNone(l.settle_for())

class ConsentTests(unittest.TestCase):
    def test_writing_is_not_sending(self):
        for words,asks in (('draft an email to Sam',True),('email Sam that I am late',False),('draft it and send it',False),
                           ("reply but don't send it yet",True),('write a prompt in the chat',False),('compose a message',True),('open this chat',True),('read the latest messages in whatsapp',True),('summarise my email from Sam',True),
                           ('message Sam that I am late',False),('start a new thread with astra',False),('tell mum I am home',False),('open the chat with Sam',True)):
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
    def test_question_is_pushed_back_once_unless_risky(self):
        for risky,want in ((False,'continue'),(True,'finish')):
            l=lane(risky=risky);l.accept(dict(verb='ask',on='',text='Which?'));l.writing=False;self.assertEqual(l.judge()[0],want)
if __name__=='__main__':unittest.main()
