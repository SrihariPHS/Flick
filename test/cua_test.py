"""The Cua Driver adapter against a pretend driver: what it lists, what it refuses, what it asks before."""
import os, sys, unittest
sys.path.insert(0,os.path.join(os.path.dirname(os.path.abspath(__file__)),'..'))
import cu3, cua, foreground

def el(i,role,parent=0,**more):
    return dict(dict(element_index=i,element_token=f's1:{i}',role=role,parent_index=parent,enabled=True),**more)
PAGE=[dict(element_index=0,element_token='s1:0',role='AXWindow',label='Page'),
      el(1,'AXTextField',label='Item',in_web_content=True),el(2,'AXButton',label='Add item'),el(3,'AXButton',label='Delete list'),
      el(4,'AXTextField',label='Password',subrole='AXSecureTextField',value='hunter2'),
      el(5,'AXCheckBox',label='Blanket',value='0'),el(6,'AXTextField',label='Name'),
      el(7,'AXRow'),el(8,'AXStaticText',7,value='Apples'),el(9,'AXStaticText',7,value='4'),el(10,'AXMenuBar',None)]

class Pretend(cua.Engine):
    def __init__(self,page=PAGE):
        super().__init__('unused');self.page=page;self.sent=[]
    def ready(self):return True
    def tool(self,name,**args):
        if name=='list_windows':return dict(structuredContent=dict(windows=[dict(pid=1,window_id=2,app_name='Pad',title='Page',layer=0)]))
        if name=='get_window_state':return dict(structuredContent=dict(elements=self.page,window_title='Page'))
        self.sent.append((name,args));return dict(content=[])
    def run(self,*steps,**host):
        result,_=self.call('act',dict(app='Pad',steps=list(steps)),host);return result
    def view(self):return cu3.translate(cua.words(self.call('state',dict(app='Pad'))[0]))

class Reading(unittest.TestCase):
    def test_lines_are_the_ones_flick_already_reads(self):
        view=Pretend().view()
        for line in ('# window "Page"','Button "Add item"','CheckBox "Blanket" = "0"','Row[r1] "Apples | 4"'):self.assertIn(line,view)
        self.assertNotIn('MenuBar',view)
        self.assertTrue(foreground.consequence(dict(steps=[dict(click='Delete list')]),{m[1]:(m[2],m[3]) for m in map(foreground.CONTROL.match,view.splitlines()) if m},view,''))
    def test_ids_stay_the_same_from_read_to_read(self):
        engine=Pretend();first=engine.view()
        engine.page=PAGE[:2]+[el(20,'AXButton',label='New')]+PAGE[2:]
        line=next(l for l in first.splitlines() if 'Delete list' in l);self.assertIn(line,engine.view())
    def test_a_password_is_neither_read_nor_typed(self):
        engine=Pretend();self.assertNotIn('hunter2',engine.view())
        for step in (dict(set='Password',value='x'),dict(type='x',into='Password')):
            self.assertTrue(engine.run(step)['isError'],step)
        self.assertEqual(engine.sent,[])

class Acting(unittest.TestCase):
    def test_it_stops_before_what_needs_a_yes(self):
        engine=Pretend();out=engine.run(dict(click='Add item'),dict(click='Delete list'),stop_before=foreground.STOP)
        self.assertEqual(out['structuredContent'],dict(act=dict(ran=1),needs_yes=dict(label='Delete list')))
        self.assertEqual([a['element_token'] for n,a in engine.sent],['s1:2'])
        self.assertFalse(engine.run(dict(click='Delete list'),stop_before=foreground.STOP,allow=['Delete list'])['isError'])
    def test_a_field_on_a_page_is_typed_into_and_another_is_written(self):
        engine=Pretend();engine.run(dict(set='Item',value='Plates'))
        self.assertEqual([n for n,_ in engine.sent],['press_key','type_text'])
        engine.sent=[];engine.run(dict(set='Name',value='Ada'))
        self.assertEqual([n for n,_ in engine.sent],['set_value'])
    def test_stop_takes_effect_before_the_next_step(self):
        engine=Pretend();result,ended=engine.call('act',dict(app='Pad',steps=[dict(click='Add item')]),{},lambda:True)
        self.assertEqual((engine.sent,ended,result['structuredContent']['act']['ran']),([],'held',0))
    def test_a_name_that_is_not_there_says_so(self):
        engine=Pretend();out=engine.run(dict(click='Nope'))
        self.assertIn('nothing labelled',cua.words(out));self.assertTrue(cu3.UNDONE.search(cua.words(out)))
    def test_telemetry_and_updates_are_off(self):
        env=cua.environment()
        self.assertEqual((env['CUA_DRIVER_RS_TELEMETRY_ENABLED'],env['CUA_DRIVER_RS_UPDATE_CHECK']),('false','false'))

if __name__=='__main__':unittest.main()
