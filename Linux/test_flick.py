import tempfile
import unittest
from pathlib import Path

from agent import Task, find_app, installed_apps, parse_reply, risky


class FakeDesktop:
    labels = {"e1": "Save", "e2": "Send"}

    def __init__(self):
        self.did = []

    def read(self):
        return 'e1 push button "Save"'

    def label(self, ident):
        return self.labels.get(ident, "")

    def __getattr__(self, verb):
        def act(*args):
            self.did.append((verb, *args))
            return f"{verb} done"
        return act


class FakeModel:
    def __init__(self, *replies):
        self.replies = list(replies)
        self.heard = []

    def ask(self, text, picture=None):
        self.heard.append(text)
        self.saw = picture
        return self.replies.pop(0)


def task(model, desktop, allow=lambda _: True):
    return Task(desktop, model, lambda _: None, allow)


class ReplyTests(unittest.TestCase):
    def test_reads_json_inside_prose(self):
        self.assertEqual(parse_reply('Sure.\n```json\n{"done":"Saved."}\n```'), {"done": "Saved."})

    def test_prose_is_not_an_action(self):
        self.assertIsNone(parse_reply("I pressed Save for you."))
        self.assertIsNone(parse_reply('{"rm":"-rf"}'))

    def test_only_consequential_presses_ask(self):
        self.assertTrue(risky({"click": "e2"}, "Send"))
        self.assertTrue(risky({"key": "shift+Delete"}, ""))
        self.assertFalse(risky({"click": "e1"}, "Save"))
        self.assertFalse(risky({"click": "e3"}, "Sender details"))


class LoopTests(unittest.TestCase):
    def test_acts_then_reads_again_before_done(self):
        model = FakeModel('{"steps":[{"click":"e1"}]}', '{"done":"Saved."}')
        desktop = FakeDesktop()
        self.assertEqual(task(model, desktop).run("save it"), "Saved.")
        self.assertEqual(desktop.did, [("click", "e1")])
        self.assertIn("Did: click done.", model.heard[1])
        self.assertIn("Screen now:", model.heard[1])

    def test_nothing_runs_after_open_until_the_new_window_is_read(self):
        model = FakeModel('{"steps":[{"open":"editor"},{"type":"hi"}]}', '{"done":"ok"}')
        desktop = FakeDesktop()
        task(model, desktop).run("write hi")
        self.assertEqual(desktop.did, [("open", "editor")])
        self.assertIn("1 later steps were not run", model.heard[1])

    def test_refused_step_is_never_pressed(self):
        desktop = FakeDesktop()
        words = task(FakeModel('{"steps":[{"click":"e2"}]}'), desktop, allow=lambda _: False).run("send it")
        self.assertIn("did not allow", words)
        self.assertEqual(desktop.did, [])

    def test_stop_ends_before_anything_else(self):
        desktop = FakeDesktop()
        job = task(FakeModel('{"steps":[{"click":"e1"}]}'), desktop)
        job.stop.set()
        self.assertEqual(job.run("save"), "Stopped.")
        self.assertEqual(desktop.did, [])

    def test_a_look_sends_the_picture_with_the_next_reading_only(self):
        desktop = FakeDesktop()
        desktop.look = lambda: b"picture"
        model = FakeModel('{"steps":[{"look":true}]}', '{"done":"61200"}')
        task(model, desktop).run("what does it say")
        self.assertEqual(model.saw, b"picture")

    def test_a_step_that_breaks_is_reported_and_the_task_goes_on(self):
        desktop = FakeDesktop()
        def broken(*_):
            raise OSError("gone")
        desktop.click = broken
        model = FakeModel('{"steps":[{"click":"e1"}]}', '{"done":"It would not press."}')
        self.assertEqual(task(model, desktop).run("save"), "It would not press.")
        self.assertIn("that step failed (OSError)", model.heard[1])

    def test_two_unreadable_replies_give_up_without_claiming_success(self):
        words = task(FakeModel("done!", "really done!"), FakeDesktop()).run("save")
        self.assertIn("could not work out", words)


class AppTests(unittest.TestCase):
    def test_finds_apps_the_way_people_name_them(self):
        with tempfile.TemporaryDirectory() as folder:
            Path(folder, "a.desktop").write_text("[Desktop Entry]\nType=Application\nName=Mousepad\nExec=mousepad %F\n")
            Path(folder, "b.desktop").write_text("[Desktop Entry]\nType=Application\nName=GNOME Calculator\nExec=gnome-calculator\n")
            Path(folder, "c.desktop").write_text("[Desktop Entry]\nType=Application\nName=Hidden\nNoDisplay=true\nExec=hidden\n")
            apps = installed_apps([Path(folder)])
        self.assertEqual(find_app("the calculator", apps)[1], ["gnome-calculator"])
        self.assertEqual(find_app("Mousepad", apps)[1], ["mousepad"])
        self.assertIsNone(find_app("hidden", apps))
        self.assertIsNone(find_app("", apps))


if __name__ == "__main__":
    unittest.main()
