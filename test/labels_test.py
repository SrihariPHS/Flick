"""What a button says decides whether it is agreed to first. One list, for the Mac and for Windows."""
import json, re, sys, unittest
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import foreground
LIST=json.loads(Path(__file__).with_name('labels.json').read_text())
def asks(label,words='',role='Button'):return bool(foreground.consequence(dict(app='Shop',steps=[dict(click='e1')]),{'e1':(role,label)},f'e1 {role} "{label}"',words))
class Labels(unittest.TestCase):
    def test_what_spends_loses_or_reaches_someone_is_agreed_to(self):
        self.assertEqual([l for l in LIST['ask'] if not asks(l)],[])
    def test_the_engine_stops_at_the_same_ones(self):
        stop=re.compile(foreground.STOP,re.I);self.assertEqual([l for l in LIST['ask'] if not stop.search(l)],[]);self.assertEqual([l for l in LIST['fine'] if stop.search(l)],[])
    def test_ordinary_ones_are_not_asked_about(self):
        self.assertEqual([l for l in LIST['fine'] if asks(l,'do the next thing here')],[])
    def test_what_nobody_mentioned_is_asked_about(self):
        for label,called,other in LIST['unasked']:
            self.assertFalse(asks(label,called),(label,called));self.assertTrue(asks(label,other),(label,other))
