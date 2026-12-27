"""Counterexamples and positive controls independent of a live provider."""
import sys, unittest
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import arithmetic, live

class Answers(unittest.TestCase):
    def test_exact_arithmetic(self):
        for x in (0,1,7,19,57,1234):
            for y in (2,3,6,17,29):
                for op,result in [('×',x*y),(' plus ',x+y),(' minus ',x-y)]:
                    self.assertEqual(arithmetic.answer(f'What’s {x}{op}{y}?'),str(result))
        for words,result in [('Calculate 7+3×4','19'),('half of 3.5','1.75'),('0.1 + 0.2','0.3'),
                             ('20% off 75','60'),('25 per cent of 18','4.5'),('2 divided by 8','0.25')]:
            self.assertEqual(arithmetic.answer(words),result)
    def test_other_requests_are_left_intact(self):
        for words in ('use Calculator for 4x7','type 8x8','2+2 and save it','2+2=5','a 3x4 photo','1/0',
                      '1/3','2**4','2026-12-24 at 9','2026-12-24','10/04/2026','1,200 + 5','9' * 500,'what is 4% of this?'):
            self.assertIsNone(arithmetic.answer(words),words)

class Evidence(unittest.TestCase):
    def test_app_launch_is_not_the_rest_of_the_task(self):
        for request,expected in [('Open Editor','finish'),('Open Editor and write a note','continue'),
                                 ('Export my draft','continue')]:
            lane=live.Live('Finder','Finder');lane.typed=request;lane.begin()
            lane.accept(dict(app='Editor'));lane.accept(dict(done='',text='Done.'))
            lane.record(*lane.next(),True,'Editor pid=1 front');lane.finish()
            self.assertEqual(lane.judge()[0],expected,request)
    def test_existing_state_and_decoys(self):
        for line,expected in [('e1 StaticText "Export in progress"','finish'),
                              ('e2 Button "Export in progress"','continue'),
                              ('e3 StaticText "Export not in progress"','continue'),
                              ('e3 StaticText "Not in progress"','continue'),
                              ('did: Export in progress','continue')]:
            lane=live.Live('Editor',line);lane.begin()
            lane.accept(dict(verb='already',on='in progress',text='Export is already running.'))
            lane.finish()
            self.assertEqual(lane.judge()[0],expected,line)
            self.assertFalse(lane.acted)
    def test_a_retry_budget_survives_ids_shortcuts_batches_and_new_rounds(self):
        for label in ('Retry','Reload','Reconnect','Try again'):
            view=f'e4 Button "{label}"\ne2 StaticText "Connection lost"'
            lane=live.Live('Editor',view);lane.begin()
            lane.accept(dict(click='e4'));lane.accept(dict(key='cmd+r'))
            for i in range(2):
                call=lane.next()
                self.assertEqual(len(call[1]['steps']),1)
                lane.record(*call,True,view.replace('e4',f'e{50+i}'))
            lane.begin();lane.accept(dict(click='e51'));lane.accept(dict(click='Stop'))
            self.assertIsNone(lane.next());lane.finish()
            self.assertEqual(lane.judge()[1]['outcome'],'partial')
    def test_typed_request_corrected_by_speech_gets_new_baseline(self):
        lane=live.Live('Editor','Draft');lane.typed='open notes';lane.begin()
        lane.accept(dict(click='e2'));lane.record(*lane.next(),True,'Notes')
        lane.hear('actually open the calendar')
        self.assertFalse(lane.acted);self.assertEqual(lane.before,'Notes')
        lane.begin();lane.accept(dict(done='Notes',text='Opened it.'));lane.finish()
        self.assertEqual(lane.judge()[0],'continue')
    def test_incomplete_reads_never_prove_removal(self):
        for view in ('','# change: window closed: "Plan"','[... omitted ...]','Fresh state:\nPlan'):
            self.assertFalse(live.proven(('gone','Plan'),'Plan',view,['window closed: Plan']))
