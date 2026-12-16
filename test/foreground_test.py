import unittest
from unittest.mock import Mock, patch
from foreground import dispatch

def request(name,**args):
    return dict(id=3,method="tools/call",params=dict(name=name,arguments=dict(app="Clock",**args)))

class FocusTests(unittest.TestCase):
    def setUp(self):
        self.call=Mock(return_value=dict(result=dict(content=[])))
        self.action=request("act",steps=[{"wait":50},{"click":"Start"}])
    @patch("foreground.guard",side_effect=["1/20",None])
    def test_focus_loss(self,guard):
        self.assertTrue(dispatch(self.action,self.call)["result"]["isError"])
        self.assertEqual(self.call.call_count,1)
        self.assertEqual(self.call.call_args.args[0]["params"]["arguments"]["steps"],[{"wait":50}])
    @patch("foreground.guard",side_effect=["1/20","1/20",None])
    def test_window_changed_since_read(self,guard):
        windows={}
        dispatch(request("state"),self.call,windows=windows)
        self.assertTrue(dispatch(self.action,self.call,windows=windows)["result"]["isError"])
        guard.assert_called_with("Clock","1/20")
        self.assertEqual(self.call.call_count,1)
    @patch("foreground.guard",return_value=None)
    def test_exception_does_not_carry_over(self,guard):
        dispatch(self.action,self.call,background=True)
        guard.assert_not_called()
        self.assertTrue(dispatch(self.action,self.call)["result"]["isError"])
        self.assertEqual(self.call.call_count,1)

class Navigation(unittest.TestCase):
    def test_commands(self):
        from foreground import navigation
        self.assertEqual(navigation("Yo, click home"),("home",1))
        self.assertEqual(navigation("Click home and then click home again"),("home",2))
        for s in ["don't click home","click send","click home or library","click home then post"]:
            self.assertIsNone(navigation(s))
    @patch("foreground.shutil",create=True)
    def test_reacquire(self,_):
        from foreground import direct
        state='# window "Video"\ne5 Link "Home"'
        with patch("foreground.guard",side_effect=["first",None,"second","second","second"]),patch("subprocess.check_output",side_effect=[state,state.replace("e5","e7"),"did: click Link", '# window "Home"']) as calls:
            self.assertEqual(direct("Safari","Click home")["outcome"],"verified")
            self.assertIn("e7",calls.call_args_list[2].args[0][-1])
    def test_no_repeat(self):
        from foreground import direct
        state='# window "Video"\ne5 Link "Home"'
        with patch("foreground.guard",return_value="same"),patch("subprocess.check_output",side_effect=[state,"did: click",state,state,state]) as calls:
            self.assertEqual(direct("Safari","Click home")["outcome"],"partial")
            self.assertEqual(sum(c.args[0][1]=="act" for c in calls.call_args_list),1)
