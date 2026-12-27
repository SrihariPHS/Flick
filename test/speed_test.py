"""Offline checks for the TerpPilot-inspired speed path."""
import sys
import unittest
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import live


class SpeedPath(unittest.TestCase):
    def test_compact_prompts_keep_the_command_contract(self):
        self.assertLess(len(live.SPEED_RULES), len(live.RULES) * .6)
        for phrase in ('Reply with JSON commands only', 'Deleting, sending, paying', 'Never repeat',
                       'use set with true or false', 'PopUpButton use set with the exact option',
                       'After a scene or window change'):
            self.assertIn(phrase, live.SPEED_RULES)
        self.assertNotIn('Web search is the only function you have.', live.SPEED_OFFLINE_RULES)

    def test_small_same_window_change_is_incremental(self):
        before = '# window "Planner"\n' + '\n'.join(
            f'e{i} Button "Item {i}"' for i in range(400))
        after = before.replace('Button "Item 20"', 'Button "Changed"')
        delta = live.changed_view(before, after)
        self.assertLess(len(delta), len(after) * .1)
        self.assertIn('Changed', delta)
        self.assertIn('Item 20', delta)

    def test_a_redrawn_control_is_still_the_same_control(self):
        plan = '# window "Shop"\ne7 Button "More copies"\ne8 PopUpButton "Pick up at" = "Any"\ne9 Button "Edit"\ne10 Button "Edit"'
        now = '# window "Shop"\ne21 Button "More copies"\ne22 PopUpButton "Pick up at" = "Fernhill"\ne23 Button "Edit"'
        self.assertEqual(live.renumbered('e7', plan, now), 'e21')
        self.assertEqual(live.renumbered('e8', plan, now), 'e22')
        # One of several alike is a guess, even when only one is left.
        self.assertIsNone(live.renumbered('e9', plan, now))
        # Two now, none now, another kind of control, or an ID nobody knows.
        self.assertIsNone(live.renumbered('e7', plan, now + '\ne30 Button "More copies"'))
        self.assertIsNone(live.renumbered('e7', plan, now.replace('More copies', 'Fewer copies')))
        self.assertIsNone(live.renumbered('e7', plan, now.replace('Button "More', 'Link "More')))
        self.assertIsNone(live.renumbered('e99', plan, now))
        # Still there: nothing to do.
        self.assertIsNone(live.renumbered('e7', plan, plan))

    def test_what_they_want_in_a_row_of_choices_goes_first(self):
        view='# window "Board"\ne1 Toggle "All rooms" off\ne2 Toggle "Kitchen" on\ne3 Toggle "Bathroom" off\ne4 Heading "Cards"\ne5 Toggle "Mute" on'
        def lane(*steps,writing=False):
            l=live.Live('Shop',view);l.begin();l.lines.extend(('step',s) for s in steps);l.writing=writing;return l
        off,on=dict(set='e2',value='false'),dict(set='e3',value='true')
        first=lambda l:(c:=l.next()) and c[1]['steps'][0]
        self.assertEqual(first(lane(off,on)),on)
        self.assertEqual(first(lane(off,dict(click='e3'))),dict(click='e3'))
        # More may follow. Alone it runs as written.
        self.assertIsNone(first(lane(off,writing=True)))
        self.assertEqual(first(lane(off)),off)
        # Once something else is chosen it is off by itself.
        l=lane(off,dict(click='e9'));l.view=view.replace('"Kitchen" on','"Kitchen" off').replace('"Bathroom" off','"Bathroom" on')
        self.assertEqual(first(l),dict(click='e9'))
        # A switch by itself is only a switch.
        mute=dict(set='e5',value='false');self.assertEqual(first(lane(mute,on)),mute)

    def test_navigation_change_gets_a_full_read(self):
        before = '# window "Planner"\n' + '\n'.join(
            f'e{i} Button "Item {i}"' for i in range(400))
        after = before.replace('# window "Planner"', '# window "Settings"')
        self.assertEqual(live.changed_view(before, after), after)


if __name__ == '__main__':
    unittest.main()
