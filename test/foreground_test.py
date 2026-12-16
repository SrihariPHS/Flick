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
