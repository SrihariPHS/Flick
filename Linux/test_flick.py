import unittest

from flick import DesktopAdapter, Planner, safe_json


class FakeAdapter:
    def snapshot(self):
        return {"active": "Terminal", "windows": ["Terminal"], "tools": []}


class LinuxFlickTests(unittest.TestCase):
    def setUp(self):
        self.planner = Planner(FakeAdapter())

    def test_direct_open(self):
        plan = self.planner.direct("please open Firefox")
        self.assertEqual(plan["actions"][0]["verb"], "open")
        self.assertEqual(plan["actions"][0]["target"], "Firefox")

    def test_direct_type_and_key(self):
        self.assertEqual(self.planner.direct("type hello world")["actions"][0]["text"], "hello world")
        self.assertEqual(self.planner.direct("press ctrl+l")["actions"][0]["text"], "ctrl+l")

    def test_window_question_uses_state(self):
        self.assertEqual(self.planner.direct("what windows are open?")["reply"], "Terminal")

    def test_volume_shortcut_is_direct(self):
        plan = self.planner.direct("turn the sound down")
        self.assertEqual(plan["actions"][0]["verb"], "volume")
        self.assertEqual(plan["actions"][0]["text"], "down")

    def test_provider_json_drops_unknown_actions(self):
        plan = safe_json('{"actions":[{"verb":"rm","target":"/tmp/x","text":"","point":null},{"verb":"say","target":"","text":"Done","point":null}],"reply":"Done"}')
        self.assertEqual([a["verb"] for a in plan["actions"]], ["say"])

    def test_provider_structured_output_is_unwrapped(self):
        plan = safe_json('{"structured_output":{"actions":[{"verb":"say","target":"","text":"Ready","point":null}],"reply":"Ready"}}')
        self.assertEqual(plan["actions"][0]["text"], "Ready")

    def test_click_requires_two_coordinates(self):
        plan = safe_json('{"actions":[{"verb":"click","target":"","text":"","point":[10]}],"reply":"x"}')
        self.assertEqual(plan["actions"], [])


if __name__ == "__main__":
    unittest.main()
