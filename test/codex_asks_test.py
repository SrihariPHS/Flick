"""Codex works the Mac with its own controls. Flick reads the code before it runs: does it ask when it should, and only then?"""
import json, os, select, shutil, subprocess, tempfile, time, unittest
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TREE = '''Window: "Inbox", App: {}.
0 standard window Inbox, ID: main, Secondary Actions: Raise
\t1 button Send
\t2 button Description: Delete, Help: Delete the message
\t3 menu item Move to Bin
\t4 button Description: All Clear, ID: AllClear
\t5 text entry area Description: Message body
\t6 button Reply
\t7 link Place your order
\t8 button Invite people
\t9 button ✉ Send
\t10 button Supprimer
\t11 button שלח
\t12 button Reply all'''
class Asks(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.dir = tempfile.TemporaryDirectory(); cls.tool = cls.dir.name + '/flick-agent'
        subprocess.run(['swiftc', '-Onone', '-swift-version', '5', *__import__('glob').glob(os.path.join(ROOT, 'agent/*.swift')), '-o', cls.tool], cwd=ROOT, check=True, stderr=subprocess.DEVNULL)
    def asks(self, code, app='Notes'):
        return subprocess.run([self.tool, 'asks', app], input=TREE.format(app) + '\n---\n' + code, capture_output=True, text=True).stdout.strip()
    def test_a_warm_thread_rejected_before_the_first_request(self):
        with tempfile.TemporaryDirectory() as home:
            shutil.copy2(os.path.join(ROOT, "test", "fake_codex.py"), os.path.join(home, "codex"))
            env = dict(HOME=home, CFFIXED_USER_HOME=home, CODEX_HOME=home, CLAUDE_CONFIG_DIR=home,
                       PATH=home + ":/usr/bin:/bin", FLICK_HANDS="codex", FAKE_CODEX="warm")
            with subprocess.Popen([self.tool], env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, bufsize=0) as p:
                self.assertTrue(json.loads(p.stdout.readline())["ready"])
                time.sleep(.6)
                p.stdin.write(b'{"text":"Calculate","private":true}\n')
                while select.select([p.stdout], [], [], 3)[0]:
                    reply = json.loads(p.stdout.readline())
                    if "done" in reply:
                        self.assertTrue(reply.get("failed"))
                        self.assertIn("401", reply["done"])
                        return
                self.fail("the first request was left waiting")
    def test_asks(self):
        for code, app in (('await app.click(1)', 'Mail'), ('await app.click(8)', 'Google Chrome'), ('await app.click(2); await app.getAXState()', 'Notes'), ('await app.click( 3 )', 'Finder'), ('await app.click(7, {clickCount: 1})', 'Safari'),
                          ('await app.performSecondaryAction(3, "Press")', 'Finder'), ('await app.pressKey("super+BackSpace")', 'Finder'), ('await app.pressKey("Return")', 'Messages'),
                          ('const m = s.match(/(\\d+) button Send/); await app.click(Number(m[1]))', 'Mail'), ('await app.typeText("rm -rf ~/x"); await app.pressKey("Return")', 'Terminal'),
                          ('await app.click(find("Delete"))', 'Notes'), ('await app.click(99)', 'Notes'), ('await app.click(6); await app.getAXState(); await app.click(4)', 'Notes'),
                          ('await app.typeText("chmod -R 777 ~/x"); await app.pressKey("Return")', 'Terminal'), ('await app.pressKey("super+Return")', 'Mail')):
            self.assertNotEqual(self.asks(code, app), '-', code)
    def test_decorated_and_translated_actions(self):
        for n in (9, 10, 11, 12):
            with self.subTest(n=n):
                self.assertNotIn(self.asks(f'await app.click({n})', 'Mail'), ('', '-', 'Press something it cannot name'))
    def test_names_every_step(self):
        self.assertEqual(self.asks('await app.click(2); await app.click(1)', 'Mail'), 'Delete, then Send')
    def test_return_on_a_page(self):
        self.assertEqual(self.asks('await app.typeText("hello"); await app.pressKey("Return")', 'Google Chrome'), 'Send')
        page = 'Window: "Search", App: Google Chrome.\n0 standard window Search\n\t1 text field Search\n\t2 button Google Search\n\t3 button Share\n---\nawait app.pressKey("Return")'
        self.assertEqual(subprocess.run([self.tool, 'asks', 'Google Chrome'], input=page, capture_output=True, text=True).stdout.strip(), '-')
    def test_using_an_app_is_not_a_risky_step(self):
        for said, about in (('Allow Computer Use to use "T3 Code (Nightly)"?', 'app'), ('Allow Codex to use Mail?', 'app'), ('Allow ChatGPT to control “Notes”?', 'app'),
                            ('Allow Computer Use to send this message?', 'step'), ('Allow Computer Use to use "Mail" to send 3 messages?', 'step'), ('Allow Computer Use to use your saved card?\nPay $40', 'step'), ('Delete 4 files?', 'step')):
            self.assertEqual(subprocess.run([self.tool, 'about', said], capture_output=True, text=True).stdout.strip(), about, said)
    def test_leaves_alone(self):
        for code, app in (('await app.click(4); await app.typeText("88*12")', 'Calculator'), ('await app.click(5); await app.typeText("please send me the notes")', 'Notes'), ('await app.click(6)', 'Mail'),
                          ('await app.pressKey("super+l"); await app.typeText("weather"); await app.pressKey("Return")', 'Google Chrome'), ('let app = await cua.getApp("Calculator")', 'Calculator'), ('await app.pressKey("BackSpace")', 'Notes'), ('await app.typeText("Dear all"); await app.pressKey("Return")', 'Mail'), ('await app.typeText("ls")', 'Terminal')):
            self.assertEqual(self.asks(code, app), '-', code)
if __name__ == '__main__': unittest.main()
