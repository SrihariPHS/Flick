import unittest
import agent,live

class Shortcuts(unittest.TestCase):
    def test_browser_navigation_only(self):
        q=dict(focus='Safari',text='please find on page')
        self.assertEqual(agent.instant_browser(q,'Safari')[0],'cmd+f')
        self.assertIsNone(agent.instant_browser(q,'Mail'))
        for text in ['press return','click','open example.com','type hello','next tab and send','please delete this']:
            self.assertIsNone(agent.instant_browser(dict(q,text=text),'Safari'))
        self.assertIsNone(agent.instant_browser(dict(q,review=True),'Safari'))

    def test_wait(self):
        self.assertTrue(live.Live.wait_requested('wait for me to join'))
        self.assertFalse(live.Live.joined('e12 Button "Join room"\ne15 StaticText "Jo joined"'))
        self.assertTrue(live.Live.joined('e4 StaticText "You joined the room"'))

    def test_help_distinguishes_sources(self):
        words='McAfee popups keep appearing'
        self.assertIn('browser is in front',agent.mac_help(words,'Safari',''))
        self.assertIn('sender',agent.mac_help(words,'Notification Center',''))
        self.assertIn('Source unknown',agent.mac_help(words,'Notes',''))
        self.assertIn('suspicious',agent.mac_help(words,'Notes','Call support'))
        self.assertIn('Open at Login',agent.mac_help('check my startup apps','Finder',''))
        self.assertEqual(agent.mac_help('open a blank file','Finder',''),'')

    def test_extra_freefall_shortcuts(self):
        for text,key in [('go back','cmd+['),('go forward','cmd+]'),('open a new tab','cmd+t'),('scroll down a page','pagedown'),('scroll up one page','pageup')]:
            self.assertEqual(agent.instant_browser(dict(focus='Safari',text=text),'Safari')[0],key)
        for text in ['go back and send','undo','reload','scroll up three pages','go forward then close it']:
            self.assertIsNone(agent.instant_browser(dict(focus='Safari',text=text),'Safari'))

    def test_stalled_read_escalates_once(self):
        x=live.Live('Preview')
        data=dict(kind='look',app='Preview',note='read')
        x.acted=True
        x.view='e2 Group "Canvas"'
        x.stuck(data)
        self.assertFalse(x.needs_visual_check(data))
        x.view='e8 Group "Canvas"'
        x.stuck(data)
        x.halt='Not pressed';self.assertFalse(x.needs_visual_check(data));x.halt=''
        self.assertTrue(x.needs_visual_check(data))
        self.assertFalse(x.needs_visual_check(data))
        x.view='e9 SecureTextField "Password"'
        x.stuck(data);x.stuck(data)
        self.assertFalse(x.needs_visual_check(data))
