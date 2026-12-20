import json
import tempfile
import unittest
from pathlib import Path
import agent
import live


class CallContext(unittest.TestCase):
    def test_scope(self):
        lane=live.Live('Practice')
        lane.hear('actually star wars 3,000 chips')
        self.assertIn('starting stack 3000',lane.context('Poker table • 2 bots • 1000 chips'))
        self.assertNotIn('starting stack',lane.context('Movie results'))
        lane.hear('Search for Star Wars 3000 chips')
        self.assertNotIn('starting stack',lane.context('Game chips'))

    def test_correction(self):
        lane=live.Live('Practice','Original lobby')
        lane.hear('no bots')
        lane.begin()
        lane.lines.append(('step',dict(click='e1')))
        lane.view='Setup'
        lane.hear('Actually start with 3000 chips')
        self.assertIsNone(lane.next())
        self.assertEqual(lane.before,'Setup')
        self.assertIn('no bots',lane.context(lane.view))

    def test_modal(self):
        lane=live.Live('Editor','e1 Button "Next"')
        lane.hear('Actually go back and change the name')
        lane.begin()
        lane.lines.extend([('step',dict(click='e1')),('step',dict(click='e2'))])
        tool,args=lane.next()
        self.assertEqual(len(args['steps']),1)
        lane.record(tool,args,True,'AXDialog\ne2 Button "Discard changes"')
        self.assertIsNone(lane.next())
        self.assertIn('foreground dialog',lane.context(lane.view))

    def test_live_question(self):
        lane=live.Live('App',question=True)
        lane.begin()
        lane.accept(dict(verb='say',on='',text='Blue'))
        lane.finish()
        self.assertEqual(lane.judge()[1],dict(outcome='answer',done='Blue'))

    def test_point_without_clicking(self):
        lane=live.Live('Settings','e9 Button "Appearance"')
        lane.begin()
        lane.accept(dict(verb='say',on='e9',text='Choose Appearance.'))
        lane.finish()
        self.assertIsNone(lane.next())
        self.assertEqual(lane.guide,'e9')
        self.assertEqual(lane.judge()[1]['outcome'],'answer')
        lane.begin()
        self.assertIsNone(lane.guide)

    def test_read_only(self):
        with tempfile.TemporaryDirectory() as root:
            trace=Path(root)/'trace'
            trace.write_text(json.dumps(dict(tool='state',text='Blue',observation=True)))
            result=agent.Recovery().evaluate({},False,{},dict(risk='reversible'),dict(outcome='reply',done='Blue'),'Which colour?',trace)
            self.assertEqual(result['outcome'],'answer')
