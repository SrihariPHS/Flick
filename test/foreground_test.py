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

    @patch("foreground.guard",return_value="1/20")
    def test_select_visible_label_via_fresh_cell(self,guard):
        def reply(text):
            return dict(result=dict(content=[dict(type='text',text=text)]))
        self.call.side_effect=[reply('e9 Cell[r2,c1] *focused\ne11 StaticText[r2,c1] = "Report"'),reply('clicked'),reply('Report selected')]
        result=dispatch(request('act',steps=[dict(selectRow='e11')]),self.call)
        self.assertEqual(self.call.call_args_list[1].args[0]['params']['arguments']['steps'],[{'click':'e9'}])
        self.assertEqual(result['result']['content'][0]['text'],'Report selected')

    def test_preparation_cannot_type_or_confirm(self):
        from foreground import preparation_allowed,row_cells
        for step in [{'click':'Delete'},{'key':'return'},{'type':'yes'},{'selectRow':'e1','click':'Confirm'}]:
            self.assertFalse(preparation_allowed('act',dict(steps=[step])))
        self.assertTrue(preparation_allowed('act',dict(steps=[dict(selectRow='e12')])))
        self.assertEqual(row_cells('e1 Cell[r1,c1]\ne2 CheckBox[r1,c1]\ne3 StaticText[r1,c1] = "Keep"'),{})

    @patch("foreground.guard",return_value="1/20")
    def test_action_uses_actual_window_state_not_dispatch_message(self,guard):
        def reply(text):
            return dict(result=dict(content=[dict(type='text',text=text)]))
        self.call.side_effect=[reply('Click sent'),reply('Still compact. View options available.')]
        result=dispatch(request('act',steps=[dict(click='Expand')]),self.call)
        self.assertEqual(self.call.call_args.args[0]['params']['name'],'state')
        self.assertEqual(result['result']['content'][0]['text'],'Still compact. View options available.')

    def test_tool_scope_replaced_between_requests(self):
        import tempfile
        from foreground import bind_targets,allowed_target
        with tempfile.TemporaryDirectory() as directory:
            flag=directory+'/mode'
            bind_targets(flag,['tempo studio','test.tempo'])
            for name in ('state','act','open','screenshot','menu'):
                self.assertFalse(allowed_target(flag,name,dict(app='Old Editor')))
                self.assertFalse(allowed_target(flag,name,{}))
                self.assertTrue(allowed_target(flag,name,dict(app='Tempo Studio')))
                self.assertTrue(allowed_target(flag,name,dict(app='test.tempo')))
            self.assertTrue(allowed_target(flag,'apps',{}))
            bind_targets(flag,['old editor'])
            self.assertFalse(allowed_target(flag,'act',dict(app='Tempo Studio')))
            bind_targets(flag,[])
            self.assertTrue(allowed_target(flag,'state',dict(app='Tempo Studio')))

    @patch('foreground.guard',side_effect=['1/7',None])
    def test_preload_discards_changed_window(self,guard):
        from foreground import observe
        self.assertEqual(observe(dict(params=dict(app='Current')),self.call,'unused'),{})
        self.assertEqual(guard.call_args_list[0].args,('Current','observe'))
        self.assertEqual(guard.call_args_list[1].args,('Current','1/7'))
        self.assertEqual(self.call.call_args.args[0]['params']['name'],'state')

    @patch('foreground.guard',return_value=None)
    def test_preload_never_activates_or_reads_background_window(self,guard):
        from foreground import observe
        self.assertEqual(observe(dict(params=dict(app='Inactive')),self.call,'unused'),{})
        self.call.assert_not_called()

    def test_preload_filters_sensitive_controls(self):
        from foreground import visible_context
        desktop=Mock()
        desktop.rpc.return_value=dict(token='1/7',text='SecureTextField')
        self.assertIsNone(visible_context(desktop,'Current'))

    def test_abandoned_read_cannot_satisfy_a_later_call(self):
        from foreground import Desktop
        import queue
        desktop=Desktop.__new__(Desktop)
        desktop.child=Mock()
        desktop.sequence=0
        desktop.replies=Mock()
        desktop.replies.get.side_effect=[queue.Empty,dict(id=1,result='old'),dict(id=2,result='fresh')]
        self.assertEqual(desktop.rpc('flick/observe',{}),{})
        self.assertEqual(desktop.rpc('tools/call',{}),'fresh')
        desktop.child.terminate.assert_not_called()

    @patch('foreground.guard',side_effect=['1/7',None])
    def test_menu_read_discarded_on_focus_loss(self,guard):
        result=dispatch(request('menu'),self.call)
        self.call.assert_called_once()
        self.assertTrue(result['result']['isError'])

    def test_timeout_does_not_replay_mutation(self):
        from foreground import Desktop
        import queue
        desktop=Desktop.__new__(Desktop)
        desktop.child=Mock()
        desktop.sequence=0
        desktop.replies=Mock()
        desktop.replies.get.side_effect=queue.Empty
        with self.assertRaises(RuntimeError):
            desktop.invoke('act',dict(app='Synthetic',steps=[dict(click='e1')]))
        desktop.child.terminate.assert_called_once()
        self.assertEqual(desktop.sequence,1)
