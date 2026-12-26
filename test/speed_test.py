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

    def test_navigation_change_gets_a_full_read(self):
        before = '# window "Planner"\n' + '\n'.join(
            f'e{i} Button "Item {i}"' for i in range(400))
        after = before.replace('# window "Planner"', '# window "Settings"')
        self.assertEqual(live.changed_view(before, after), after)


if __name__ == '__main__':
    unittest.main()
