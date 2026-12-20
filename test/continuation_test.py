"""Host checks for look-ahead plans. No live desktop or model required."""
import sys, unittest
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import live

class ContinuationTests(unittest.TestCase):
    start='App pid=1 front\n# window "Layout"\ne1 Button "Blue"\ne2 Button "Preview"\ne3 StaticText = "Selected: Red, 1000 px"'
    after=start.replace('Red, 1000','Blue, 3000')
    guard=dict(verb='when',on='e2',text='Selected: Blue, 3,000 px')
    def plan(self,view):
        lane=live.Live('App',self.start)
        lane.staged=True
        lane.begin()
        lane.accept(dict(verb='click',on='e1',text=''))
        lane.accept(self.guard)
        lane.accept(dict(verb='look',on='',text=''))
        call=lane.next()
        self.assertEqual(call[1]['steps'],[dict(click='e1')])
        lane.record(*call,True,view)
        return lane

    def test_separate_dispatch_and_no_guard_replay(self):
        lane=self.plan(self.after)
        self.assertEqual(lane.next(),('act',dict(app='App',steps=[dict(click='e2')])))
        lane.begin()
        lane.accept(self.guard)
        self.assertIsNone(lane.next())

    def test_guard_rejects_drift_and_ambiguous_evidence(self):
        for view in (self.start,self.after.replace('3000','3001'),self.after.replace('Blue,','Red,'),
                     self.after.replace('Preview','Send'),self.after.replace('Layout','Other'),
                     self.after.replace('e3','e4')+'\ne5 Button "Other"',self.after.replace('StaticText','Button'),
                     self.after+'\ne9 StaticText "Save failed"',self.after+'\nAXDialog',
                     self.after+'\ne2 Button "Preview"',self.after+'\n# window "Popup"'):
            with self.subTest(view=view):
                lane=self.plan(view)
                self.assertIsNone(lane.next())
                self.assertTrue(lane.halt)

    def test_snapshot_reuse_is_immediate_same_app_only(self):
        lane=self.plan(self.after)
        self.assertEqual(lane.post_action_read('App'),self.after)
        self.assertFalse(lane.post_action_read('Other'))
        lane.snapshot_at-=1
        self.assertFalse(lane.post_action_read('App'))
        self.assertFalse(self.plan(self.start).post_action_read('App'))

    def test_correction_discards_queued_guard(self):
        lane=self.plan(self.after)
        lane.hear('Make it blue');lane.hear('Actually make it red')
        self.assertIsNone(lane.next())

    def test_zero_requires_exact_option_and_complete_count(self):
        old=self.start.replace('Blue','No guests').replace('Red','2 guests')
        current=old.replace('2 guests','No guests')
        self.assertTrue(live.guard_matches(old,current,'e2','Selected: 0 guests, 1000 px'))
        self.assertFalse(live.guard_matches(old.replace('No guests','One guest'),current,'e2','Selected: 0 guests, 1000 px'))
        self.assertFalse(live.guard_matches(old,current,'e2','Selected: 10 guests, 1000 px'))

    def test_label_id_churn_permits_only_a_bound_guard(self):
        after=self.after.replace('e3','e5')
        lane=self.plan(after)
        self.assertEqual(lane.next()[1]['steps'],[dict(click='e2')])
        lane=self.plan(after)
        lane.lines.clear()
        lane.lines.append(('step',dict(click='e2')))
        self.assertIsNone(lane.next())
        self.assertTrue(lane.halt)
