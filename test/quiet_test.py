import unittest
from outcomes import parse

class QuietTests(unittest.TestCase):
    def test_silent_signal_only_for_quiet_actions(self):
        self.assertEqual(parse("[[FLICK:done]]", quiet=True)["done"], "Done.")
        self.assertEqual(parse("[[FLICK:done]]")["outcome"], "reported")

    def test_blockers_and_questions_pass_through(self):
        for state in ("partial", "blocked", "ask"):
            result = parse("Choose a window.\n[[FLICK:" + state + "]]", quiet=True)
            self.assertEqual(result["outcome"], state)
            self.assertEqual(result["done"], "Choose a window.")
        self.assertEqual(parse("", quiet=True)["outcome"], "blocked")

class RecoveryTests(unittest.TestCase):
    def test_internal_plan_is_not_a_reply(self):
        result=parse('{"strokes":[]}',"make 10")
        self.assertEqual(result['outcome'],'partial')
        self.assertNotIn('strokes',result['done'])
