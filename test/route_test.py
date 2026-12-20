import unittest
import live

class Routes(unittest.TestCase):
    def test_no_guesses(self):
        for text in ('open Settings and send','close Settings','do not open Settings','open Settings unless locked','click Delete','open Settings and Settings','open Settings then pay','open Settings?'):
            self.assertIsNone(live.LocalRoute.parse(text),text)
        for view in ('e1 Button "Settings" disabled','e1 Button "Settings"\ne2 Button "Settings"','AXSheet\ne1 Button "Settings"'):
            self.assertEqual(live.LocalRoute.parse('Open Settings').advance(view)[0],'fallback')

    def test_rebind(self):
        route=live.LocalRoute.parse('Open Settings then Appearance')
        a='e5 Button "Settings"'
        self.assertEqual(route.advance(a),('click','e5'))
        self.assertEqual(route.advance(a)[0],'inspect')
        self.assertEqual(route.advance('# window "Settings"\ne5 Button "Delete"\ne8 Button "Appearance"'),('click','e8'))
        self.assertEqual(route.advance('# window "Appearance"'),('done','appearance'))

    def test_reference(self):
        self.assertTrue(live.explicit_target(dict(text='Open Settings',points=[[1,2]])))
        self.assertFalse(live.explicit_target(dict(text='Open Settings',authority='this one')))
        self.assertFalse(live.explicit_target(dict(text='show me this button')))
        self.assertFalse(live.explicit_target(dict(text='Open Settings',review=True)))

    def test_practice_guard(self):
        words='Change 1,000 chips to 8,000 chips and resume once.'
        before='# window "Private practice"\ne1 StaticText "Players: Sky & Kai | 2 bots | 1,000 chips"\ne2 Button "Edit settings"'
        edit='e4 StaticText "Seated: Sky & Kai • 2 bots • Selected: 1,000 chips"\ne2 Button "Resume round"\ne5 Button "8,000 chips"'
        for bad in (words+' Send it.',words.replace('8,000','8,10'),words.replace('1,000','2000')):
            self.assertIsNone(live.PracticeSetup.parse(bad,before))
        self.assertIsNone(live.PracticeSetup.parse(words,before.replace('practice','tournament')))
        r=live.PracticeSetup.parse(words,before)
        self.assertEqual(r.advance(before),('click','e2'))
        for wrong in ('3 bots','12 bots','no bots'):
            self.assertEqual(r.advance(edit.replace('2 bots',wrong))[0],'inspect')
        self.assertEqual(r.advance(edit.replace('Kai','Kai and Jo'))[0],'inspect')
        self.assertEqual(r.advance(edit+'\ne9 StaticText "Entry fee"')[0],'inspect')
        self.assertEqual(r.advance(edit),('click','e5'))
        self.assertEqual(r.advance(edit)[0],'inspect')
        after=edit.replace('1,000','8,000')
        self.assertEqual(r.advance(after),('click','e2'))
        self.assertEqual(r.advance(after)[0],'inspect')
        self.assertEqual(r.advance(after+'\ne9 StaticText "Game resumed"')[0],'done')

    def test_focused_and_unverified_controls(self):
        r=live.LocalRoute.parse('Open settings')
        self.assertEqual(r.advance('e2 Button "Settings" *focused'),('click','e2'))
        self.assertEqual(r.advance('e3 StaticText "Settings"')[0],'inspect')
        self.assertEqual(r.advance('e4 Tab "Settings" *selected')[0],'done')
